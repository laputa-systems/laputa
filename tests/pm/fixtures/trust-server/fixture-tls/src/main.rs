#![forbid(unsafe_code)]
//! Disposable HTTPS file server for the trust-update transport tests.
//!
//! `trust-fixture-server CHAIN KEY PORTFILE DOCROOT [--drip BYTES --delay-ms MS]`
//! binds an ephemeral 127.0.0.1 port, publishes it in PORTFILE and serves until killed.
//! Unknown paths and paths that leave DOCROOT get 404. `--drip` sends bodies in
//! BYTES-sized pieces, MS apart, so a test can kill a client mid-download.

use std::error::Error;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use rustls::pki_types::pem::PemObject;
use rustls::pki_types::{CertificateDer, PrivateKeyDer};
use rustls::{ServerConfig, ServerConnection, StreamOwned};

const MAX_REQUEST_HEAD: u64 = 64 * 1024;

#[derive(Clone, Copy)]
struct Pace {
    piece: usize,
    delay: Duration,
}

fn resolve(docroot: &Path, target: &str) -> Option<PathBuf> {
    let path = docroot.join(target.strip_prefix('/')?).canonicalize().ok()?;
    (path.starts_with(docroot) && path.is_file()).then_some(path)
}

fn serve(socket: TcpStream, config: Arc<ServerConfig>, docroot: &Path, pace: Pace) -> io::Result<()> {
    let connection = ServerConnection::new(config).map_err(io::Error::other)?;
    let mut stream = StreamOwned::new(connection, socket);

    let mut head = BufReader::new(Read::by_ref(&mut stream).take(MAX_REQUEST_HEAD));
    let mut request = String::new();
    head.read_line(&mut request)?;
    let mut header = String::new();
    while header != "\r\n" {
        header.clear();
        if head.read_line(&mut header)? == 0 {
            return Err(io::ErrorKind::UnexpectedEof.into());
        }
    }

    let mut words = request.split(' ');
    let method = words.next().unwrap_or_default();
    let file = match method {
        "GET" | "HEAD" => words.next().and_then(|target| resolve(docroot, target)),
        _ => None,
    };
    let (status, body) = match file {
        Some(path) => ("200 OK", std::fs::read(path)?),
        None => ("404 Not Found", Vec::new()),
    };
    write!(stream, "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len())?;
    if method == "GET" {
        for piece in body.chunks(pace.piece) {
            stream.write_all(piece)?;
            stream.flush()?;
            thread::sleep(pace.delay);
        }
    }
    stream.conn.send_close_notify();
    stream.flush()
}

fn main() -> Result<(), Box<dyn Error>> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let (chain, key, port_file, docroot, pace) = match args[..] {
        [chain, key, port_file, docroot] => (chain, key, port_file, docroot, Pace { piece: 64 * 1024, delay: Duration::ZERO }),
        [chain, key, port_file, docroot, "--drip", piece, "--delay-ms", delay] => {
            let pace = Pace { piece: piece.parse::<std::num::NonZeroUsize>()?.get(), delay: Duration::from_millis(delay.parse()?) };
            (chain, key, port_file, docroot, pace)
        }
        _ => return Err("usage: trust-fixture-server CHAIN KEY PORTFILE DOCROOT [--drip BYTES --delay-ms MS]".into()),
    };

    let docroot: Arc<Path> = Path::new(docroot).canonicalize()?.into();
    let chain = CertificateDer::pem_file_iter(chain)?.collect::<Result<Vec<_>, _>>()?;
    let config = ServerConfig::builder_with_provider(Arc::new(rustls_graviola::default_provider()))
        .with_safe_default_protocol_versions()?
        .with_no_client_auth()
        .with_single_cert(chain, PrivateKeyDer::from_pem_file(key)?)?;
    let config = Arc::new(config);

    let listener = TcpListener::bind("127.0.0.1:0")?;
    let staged = format!("{port_file}.tmp");
    std::fs::write(&staged, listener.local_addr()?.port().to_string())?;
    std::fs::rename(staged, port_file)?;

    for socket in listener.incoming() {
        let socket = socket?;
        let (config, docroot) = (config.clone(), docroot.clone());
        // Rejected handshakes and killed clients are what the tests provoke.
        thread::spawn(move || drop(serve(socket, config, &docroot, pace)));
    }
    Ok(())
}
