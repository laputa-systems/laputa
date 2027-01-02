use graviola::hashing::{Hash, Sha256};
use graviola::signing::ecdsa::{P256, SigningKey};
use rcgen::PublicKeyData;

pub struct FixtureKey {
    pub signing: SigningKey<P256>,
    public: [u8; 65],
}

impl FixtureKey {
    pub fn generate(params: &mut rcgen::CertificateParams) -> Self {
        let signing = SigningKey::<P256>::generate().expect("fixture P-256 key");
        let public = signing.private_key.public_key_uncompressed();
        let key = Self { signing, public };
        let digest = Sha256::hash(&public);
        let mut serial = digest.as_ref()[..20].to_vec();
        serial[0] &= 0x7f;
        params.serial_number = Some(rcgen::SerialNumber::from_slice(&serial));
        let key_id = Sha256::hash(&key.subject_public_key_info());
        params.key_identifier_method = rcgen::KeyIdMethod::PreSpecified(key_id.as_ref()[..20].to_vec());
        key
    }
}

impl PublicKeyData for FixtureKey {
    fn der_bytes(&self) -> &[u8] { &self.public }
    fn algorithm(&self) -> &'static rcgen::SignatureAlgorithm { &rcgen::PKCS_ECDSA_P256_SHA256 }
}

impl rcgen::SigningKey for FixtureKey {
    fn sign(&self, msg: &[u8]) -> Result<Vec<u8>, rcgen::Error> {
        self.signing.sign_asn1::<Sha256>(&[msg], &mut [0u8; 72])
            .map(<[u8]>::to_vec).map_err(|_| rcgen::Error::RemoteKeyError)
    }
}
