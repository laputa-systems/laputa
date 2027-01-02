use sha2::Digest;
use std::io::{self, Read};

pub(crate) enum Algorithm {
    Md5,
    Sha1,
    Sha256,
    Sha512,
}

impl Algorithm {
    pub(crate) fn parse(name: &str) -> Option<Self> {
        Some(match name {
            "md5" => Self::Md5,
            "sha1" => Self::Sha1,
            "sha256" => Self::Sha256,
            "sha512" => Self::Sha512,
            _ => return None,
        })
    }

    pub(crate) fn digest(self, file: impl Read) -> io::Result<String> {
        match self {
            Self::Md5 => stream::<md5::Md5>(file),
            Self::Sha1 => stream::<sha1::Sha1>(file),
            Self::Sha256 => stream::<sha2::Sha256>(file),
            Self::Sha512 => stream::<sha2::Sha512>(file),
        }
    }
}

fn stream<D: Digest>(mut file: impl Read) -> io::Result<String> {
    let mut digest = D::new();
    let mut buffer = [0; 16 * 1024];
    loop {
        match file.read(&mut buffer) {
            Ok(0) => break,
            Ok(n) => digest.update(&buffer[..n]),
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e),
        }
    }
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let bytes = digest.finalize();
    let mut text = String::with_capacity(bytes.len() * 2);
    for &byte in bytes.iter() {
        text.push(char::from(HEX[usize::from(byte >> 4)]));
        text.push(char::from(HEX[usize::from(byte & 15)]));
    }
    Ok(text)
}
