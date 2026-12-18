//! Read-only check of `HeatzyClient::get_mode` against the real Heatzy API.
//! It never sends a command to the radiator.
//!
//! HEATZY_APP_ID=... HEATZY_USERNAME=... HEATZY_PASSWORD=... [HEATZY_TOKEN=...] \
//!   cargo run -p radiator-toolkit --example heatzy_get_mode -- [--raw] <did> [<did> ...]
//!
//! With --raw, also print the `attr` object returned by Heatzy (the device ID is masked).

use std::env;
use std::sync::{Arc, RwLock};

use radiator_toolkit::{masked_did, HeatzyClient};

#[tokio::main]
async fn main() {
    let var = |name: &str| env::var(name).unwrap_or_else(|_| panic!("Missing env var {name}"));
    let args: Vec<String> = env::args().skip(1).collect();
    let raw = args.iter().any(|a| a == "--raw");
    let dids: Vec<String> = args.into_iter().filter(|a| a != "--raw").collect();
    if dids.is_empty() {
        eprintln!("Usage: heatzy_get_mode <did> [<did> ...]");
        std::process::exit(2);
    }

    // An empty or stale token is fine: get_mode logs in again on a 4xx answer.
    let token = Arc::new(RwLock::new(env::var("HEATZY_TOKEN").unwrap_or_default()));
    let client = HeatzyClient::new(
        var("HEATZY_APP_ID"),
        var("HEATZY_USERNAME"),
        var("HEATZY_PASSWORD"),
        token,
    );

    let mut failed = false;
    for did in &dids {
        if raw {
            match client.get_device_data(did).await {
                Ok(body) => {
                    let json = serde_json::from_str::<serde_json::Value>(&body).ok();
                    let updated_at = json
                        .as_ref()
                        .and_then(|v| v.get("updated_at"))
                        .map(|u| u.to_string())
                        .unwrap_or_else(|| "<absent>".to_string());
                    let attr = json
                        .as_ref()
                        .and_then(|v| v.get("attr"))
                        .map(|a| a.to_string())
                        .unwrap_or_else(|| body.replace(did.as_str(), &masked_did(did)));
                    println!("{} updated_at = {}", masked_did(did), updated_at);
                    println!("{} attr = {}", masked_did(did), attr);
                }
                Err(e) => println!("{} raw -> ERROR {}", masked_did(did), e),
            }
        }
        match client.get_mode(did).await {
            Ok(mode) => println!("{} -> {:?}", masked_did(did), mode),
            Err(e) => {
                failed = true;
                println!("{} -> ERROR {}", masked_did(did), e);
            }
        }
    }
    if failed {
        std::process::exit(1);
    }
}
