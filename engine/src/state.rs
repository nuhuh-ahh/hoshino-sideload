use std::path::PathBuf;
use std::sync::atomic::AtomicBool;
use std::sync::{Mutex, OnceLock};

use isideload::auth::apple_account::TwoFactorCallbackResponse;
use isideload::dev::teams::DeveloperTeam;
use isideload::sideload::sideloader::Sideloader;
use isideload::util::callbacks::{ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox};
use tokio::sync::oneshot;

pub type MySideloader = Sideloader<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>;

/// Logged-in state: the sideloader plus display info for the account.
pub struct Session {
    pub sideloader: MySideloader,
    pub email: String,
    pub first_name: Option<String>,
    pub last_name: Option<String>,
    pub teams: Vec<DeveloperTeam>,
    pub team: DeveloperTeam,
    pub anisette_url: String,
}

pub struct Engine {
    pub data_dir: PathBuf,
    pub mock: bool,
    /// Only one operation that needs the Apple session runs at a time.
    pub sideloader: tokio::sync::Mutex<Option<Session>>,
    pub login_busy: AtomicBool,
}

impl Engine {
    pub fn new(data_dir: PathBuf, mock: bool) -> Self {
        Self {
            data_dir,
            mock,
            sideloader: tokio::sync::Mutex::new(None),
            login_busy: AtomicBool::new(false),
        }
    }

    pub fn storage_dir(&self) -> PathBuf {
        self.data_dir.join("storage")
    }
}

/// Channel used by the 2FA callback to wait for the UI's answer.
pub fn tf_tx() -> &'static Mutex<Option<oneshot::Sender<TwoFactorCallbackResponse>>> {
    static TX: OnceLock<Mutex<Option<oneshot::Sender<TwoFactorCallbackResponse>>>> = OnceLock::new();
    TX.get_or_init(|| Mutex::new(None))
}

/// Channel used by the "max certificates reached" callback.
pub fn max_certs_tx() -> &'static Mutex<Option<oneshot::Sender<Option<Vec<String>>>>> {
    static TX: OnceLock<Mutex<Option<oneshot::Sender<Option<Vec<String>>>>>> = OnceLock::new();
    TX.get_or_init(|| Mutex::new(None))
}
