//! The Mac client always uses the same service. Integration-test builds alone
//! can substitute an ephemeral loopback port. Folder state never selects a URL.
use crate::store::MAX_CHANGE;
use serde::{Deserialize, Serialize};
use tokio_tungstenite::tungstenite::protocol::WebSocketConfig;

#[cfg(not(feature = "loopback-tests"))]
pub fn endpoint() -> String {
    "wss://coset.petitnau.com/sync".to_owned()
}

#[cfg(feature = "loopback-tests")]
pub fn endpoint() -> String {
    let port = std::env::var("COSET_TEST_PORT")
        .ok()
        .and_then(|s| s.parse::<u16>().ok())
        .unwrap_or(0);
    format!("ws://127.0.0.1:{port}/sync")
}

pub fn websocket_config() -> WebSocketConfig {
    WebSocketConfig::default()
        .max_message_size(Some(MAX_CHANGE + 128))
        .max_frame_size(Some(MAX_CHANGE + 128))
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Member {
    pub username: String,
    pub ticket: String,
}
#[derive(Serialize, Deserialize)]
pub struct Hello {
    pub version: u8,
    pub room: String,
    pub epoch: String,
    pub after: i64,
    pub member: Member,
}
#[derive(Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Control {
    Welcome { epoch: String, through: i64 },
    Ack { tag: String },
    Error { message: String },
}
