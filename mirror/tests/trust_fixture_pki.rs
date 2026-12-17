use std::path::Path;

use base64ct::{Base64, Encoding};
use graviola::hashing::{Hash, Sha256};
use rcgen::{BasicConstraints, Certificate, CertificateParams, DnType, ExtendedKeyUsagePurpose, IsCa, Issuer, KeyUsagePurpose, PublicKeyData};

mod support;
use support::FixtureKey;

fn ca_params(name: &str) -> CertificateParams {
    let mut params = CertificateParams::new(vec![]).unwrap();
    params.distinguished_name.push(DnType::CommonName, name);
    params.is_ca = IsCa::Ca(BasicConstraints::Unconstrained);
    params.key_usages = vec![KeyUsagePurpose::DigitalSignature, KeyUsagePurpose::KeyCertSign, KeyUsagePurpose::CrlSign];
    params
}

fn server_params(name: &str, guest: bool) -> CertificateParams {
    let mut sans = vec!["localhost".into(), "127.0.0.1".into()];
    if guest { sans.push("10.0.2.2".into()); }
    let mut params = CertificateParams::new(sans).unwrap();
    params.distinguished_name.push(DnType::CommonName, name);
    params.is_ca = IsCa::NoCa;
    params.key_usages = vec![KeyUsagePurpose::DigitalSignature];
    params.extended_key_usages = vec![ExtendedKeyUsagePurpose::ServerAuth];
    params
}

fn write_key(dir: &Path, name: &str, key: &FixtureKey) {
    let mut buffer = [0; 256];
    let der = key.signing.to_pkcs8_der(&mut buffer).unwrap();
    let encoded = Base64::encode_string(der);
    let mut pem = String::from("-----BEGIN PRIVATE KEY-----\n");
    for chunk in encoded.as_bytes().chunks(64) {
        pem.push_str(std::str::from_utf8(chunk).unwrap());
        pem.push('\n');
    }
    pem.push_str("-----END PRIVATE KEY-----\n");
    std::fs::write(dir.join(format!("{name}.key")), pem).unwrap();
}

fn write_cert(dir: &Path, name: &str, cert: &Certificate) {
    std::fs::write(dir.join(format!("{name}.crt")), cert.pem()).unwrap();
}

#[test]
#[ignore]
fn generate_trust_fixture_pki() {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../tests/pm/fixtures/trust-update/tls");
    std::fs::create_dir_all(&dir).unwrap();
    let mut roots = Vec::new();
    for (file, name) in [("ca-a", "Test Root A"), ("ca-b", "Test Root B"), ("cross-r1", "Test Cross Root 1"), ("cross-r2", "Test Cross Root 2")] {
        let mut params = ca_params(name);
        let key = FixtureKey::generate(&mut params);
        let cert = params.self_signed(&key).unwrap();
        write_key(&dir, file, &key);
        write_cert(&dir, file, &cert);
        roots.push((params, key));
    }
    for (file, ca, guest) in [("server-a", 0, false), ("server-b", 1, false), ("server-guest", 0, true)] {
        let mut params = server_params(if guest { "laputa-guest-fixture" } else { "localhost" }, guest);
        let key = FixtureKey::generate(&mut params);
        let cert = params.signed_by(&key, &Issuer::from_params(&roots[ca].0, &roots[ca].1)).unwrap();
        write_key(&dir, file, &key);
        write_cert(&dir, file, &cert);
    }
    for (name, common, leaf) in [("inter", "Test Leaf Intermediate", "ee-cross"), ("control-inter", "Test Control Intermediate", "ee-control")] {
        let mut params = ca_params(common);
        let key = FixtureKey::generate(&mut params);
        write_key(&dir, name, &key);
        let first = params.signed_by(&key, &Issuer::from_params(&roots[2].0, &roots[2].1)).unwrap();
        let first_name = if name == "inter" { "inter-r1" } else { name };
        write_cert(&dir, first_name, &first);
        let second = if name == "inter" {
            let cert = params.signed_by(&key, &Issuer::from_params(&roots[3].0, &roots[3].1)).unwrap();
            write_cert(&dir, "inter-r2", &cert);
            Some(cert)
        } else { None };
        let mut leaf_params = server_params("localhost", false);
        let leaf_key = FixtureKey::generate(&mut leaf_params);
        let leaf_cert = leaf_params.signed_by(&leaf_key, &Issuer::from_params(&params, &key)).unwrap();
        write_key(&dir, leaf, &leaf_key);
        write_cert(&dir, leaf, &leaf_cert);
        let chain = if name == "inter" { "chain-cross-r1.pem" } else { "chain-control.pem" };
        std::fs::write(dir.join(chain), format!("{}{}", leaf_cert.pem(), first.pem())).unwrap();
        if let Some(cert) = second {
            std::fs::write(dir.join("chain-cross-r2.pem"), format!("{}{}", leaf_cert.pem(), cert.pem())).unwrap();
            let hash = Sha256::hash(&key.subject_public_key_info());
            let digest: String = hash.as_ref().iter().map(|byte| format!("{byte:02x}")).collect();
            std::fs::write(dir.join("inter.spki-sha256"), digest).unwrap();
        }
    }
}
