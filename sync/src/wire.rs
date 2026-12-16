//! The relay sees a random room ID, record type, keyed duplicate tag, timing,
//! and ciphertext lengths. Keys remain with the writers. Presence is ephemeral.
use crate::store::{ASSET, CHANGE, MAX_ASSET, MAX_CHANGE, PRESENCE};
use anyhow::{anyhow, ensure, Context, Result};
use chacha20poly1305::{
    aead::{Aead, Payload},
    KeyInit, XChaCha20Poly1305, XNonce,
};
use coset_core::{decode, encode, random};
use serde::{Deserialize, Serialize};
use tokio_tungstenite::tungstenite::protocol::WebSocketConfig;
use url::Url;

/// The global creation token is never transmitted. The host can keep this
/// single-room proof to reconnect even if the relay database is replaced.
pub fn creation_proof(secret: &str, room: &str) -> String {
    let key = blake3::derive_key("Coset v1 room creation proof", secret.as_bytes());
    encode(blake3::keyed_hash(&key, room.as_bytes()).as_bytes())
}

#[derive(Serialize, Deserialize, Clone)]
pub struct Invite {
    pub url: String,
    #[serde(default)]
    pub nearby: Option<String>,
    pub key: [u8; 32],
}

impl Invite {
    pub fn fresh(url: &str) -> Result<Self> {
        Ok(Self {
            url: validate_url(url)?,
            nearby: None,
            key: random(),
        })
    }
    pub fn code(&self) -> String {
        let mut endpoints = self.url.clone();
        if let Some(nearby) = &self.nearby {
            endpoints.push('\n');
            endpoints.push_str(nearby);
        }
        format!(
            "coset://v1/{}#{}",
            encode(endpoints.as_bytes()),
            encode(&self.key)
        )
    }
    pub fn parse(code: &str) -> Result<Self> {
        let (endpoint, secret) = code
            .trim()
            .strip_prefix("coset://v1/")
            .and_then(|v| v.split_once('#'))
            .context("Expected a Coset invite")?;
        let bytes = decode(endpoint)?;
        let mut urls = std::str::from_utf8(&bytes)?.lines();
        let url = validate_url(urls.next().context("Missing endpoint")?)?;
        let nearby = urls.next().map(validate_url).transpose()?;
        ensure!(urls.next().is_none(), "Too many endpoints");
        let key = decode(secret)?
            .try_into()
            .map_err(|_| anyhow!("Invalid invite key"))?;
        Ok(Self { url, nearby, key })
    }
    pub fn room(&self) -> String {
        blake3::keyed_hash(&self.key, b"Coset v1 room")
            .to_hex()
            .to_string()
    }
    fn tag(&self, kind: u8, body: &[u8]) -> [u8; 32] {
        let mut h = blake3::Hasher::new_keyed(&self.key);
        h.update(b"Coset v1 frame").update(&[kind]).update(body);
        *h.finalize().as_bytes()
    }
    pub fn seal(&self, kind: u8, body: &[u8]) -> Result<Vec<u8>> {
        let mut packet = Vec::with_capacity(body.len() + 73);
        packet.push(kind);
        let tag = if kind == PRESENCE {
            random()
        } else {
            self.tag(kind, body)
        };
        packet.extend_from_slice(&tag);
        let n = random::<24>();
        let cipher = XChaCha20Poly1305::new((&self.key).into());
        let sealed = cipher
            .encrypt(
                XNonce::from_slice(&n),
                Payload {
                    msg: body,
                    aad: &packet,
                },
            )
            .map_err(|_| anyhow!("Encryption failed"))?;
        packet.extend_from_slice(&n);
        packet.extend_from_slice(&sealed);
        validate_packet(&packet)?;
        Ok(packet)
    }
    pub fn open(&self, packet: &[u8]) -> Result<(u8, Vec<u8>)> {
        validate_packet(packet)?;
        let cipher = XChaCha20Poly1305::new((&self.key).into());
        let body = cipher
            .decrypt(
                XNonce::from_slice(&packet[33..57]),
                Payload {
                    msg: &packet[57..],
                    aad: &packet[..33],
                },
            )
            .map_err(|_| anyhow!("Unauthenticated record"))?;
        let kind = packet[0];
        ensure!(
            kind == PRESENCE || self.tag(kind, &body) == packet[1..33],
            "Bad change tag"
        );
        Ok((kind, body))
    }
}
pub fn validate_url(endpoint: &str) -> Result<String> {
    ensure!(endpoint.len() <= 1024, "Endpoint too long");
    let url = Url::parse(endpoint.trim()).context("Enter a ws:// or wss:// address")?;
    ensure!(
        matches!(url.scheme(), "ws" | "wss")
            && url.host().is_some()
            && url.username().is_empty()
            && url.password().is_none()
            && url.fragment().is_none()
            && url.query().is_none(),
        "Expected ws:// or wss:// without credentials, query, or fragment"
    );
    Ok(url.to_string())
}
pub fn validate_packet(b: &[u8]) -> Result<()> {
    ensure!(b.len() >= 73, "Truncated packet");
    let max = match b[0] {
        CHANGE => MAX_CHANGE,
        ASSET => MAX_ASSET,
        PRESENCE => 4096,
        _ => return Err(anyhow!("Unknown packet type")),
    };
    ensure!(b.len() <= max + 73, "Oversized packet");
    Ok(())
}
pub fn websocket_config() -> WebSocketConfig {
    WebSocketConfig::default()
        .max_message_size(Some(MAX_CHANGE + 128))
        .max_frame_size(Some(MAX_CHANGE + 128))
}
#[derive(Serialize, Deserialize)]
pub struct Hello {
    pub version: u8,
    pub room: String,
    pub epoch: String,
    pub after: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub create: Option<String>,
}
#[derive(Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Control {
    Welcome { epoch: String, through: i64 },
    Ack { tag: String },
    Error { message: String },
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn encryption_roundtrip_and_tamper_detection() -> Result<()> {
        let a = Invite::fresh("ws://127.0.0.1:7654")?;
        let b = Invite::parse(&a.code())?;
        let mut frame = a.seal(CHANGE, b"our paper")?;
        assert_eq!(b.open(&frame)?.1, b"our paper");
        assert!(Invite::fresh(&b.url)?.open(&frame).is_err());
        let last = frame.len() - 1;
        frame[last] ^= 1;
        assert!(b.open(&frame).is_err());
        frame[last] ^= 1;
        frame[0] = PRESENCE;
        assert!(b.open(&frame).is_err());
        assert!(Invite::fresh("file:///etc/").is_err());
        Ok(())
    }
}
