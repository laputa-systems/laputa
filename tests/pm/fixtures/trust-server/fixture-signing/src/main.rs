use graviola::signing::eddsa::Ed25519SigningKey;
use std::io::{self, Read, Write};

fn sign(seed: &[u8], message: &[u8]) -> Result<([u8; 32], [u8; 64]), Box<dyn std::error::Error>> {
    let key = Ed25519SigningKey::from_bytes(seed)?;
    Ok((key.public_key().as_bytes(), key.sign(message)))
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut input = Vec::new();
    io::stdin().read_to_end(&mut input)?;
    if input.len() < 32 {
        return Err("expected a 32-byte seed followed by the message".into());
    }
    let (public, signature) = sign(&input[..32], &input[32..])?;
    let mut output = io::stdout().lock();
    output.write_all(&public)?;
    output.write_all(&signature)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::sign;

    fn hex<const N: usize>(value: &str) -> [u8; N] {
        std::array::from_fn(|i| u8::from_str_radix(&value[i * 2..i * 2 + 2], 16).unwrap())
    }

    #[test]
    fn rfc8032_empty_message_vector() {
        let seed = hex::<32>("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60");
        let expected_public = hex::<32>("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a");
        let expected_signature = hex::<64>(concat!(
            "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155",
            "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
        ));
        assert_eq!(sign(&seed, b"").unwrap(), (expected_public, expected_signature));
    }
}
