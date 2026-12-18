//! Write-then-read check of `HeatzyClient::set_mode` / `get_mode` against the real Heatzy API.
//! WARNING: this sends real commands to the radiators.
//!
//! HEATZY_APP_ID=... HEATZY_USERNAME=... HEATZY_PASSWORD=... [HEATZY_TOKEN=...] \
//!   cargo run -p radiator-toolkit --example heatzy_mode_roundtrip -- [--rounds N] [--wait SECS] [--start M1,M2,...] <did> [<did> ...]
//!
//! --start gives the starting modes (CFT, ECO, FRO or STOP, one per DID, in order) instead of reading
//! them from Heatzy, which can report a change several minutes late.
//!
//! 1. Read the starting mode of every radiator. If one cannot be read, stop without sending anything.
//! 2. For each round: set every radiator to a mode different from its starting mode,
//!    wait, read the modes back and compare them with the ones sent.
//! 3. Whatever happened (errors, mismatches, Ctrl-C during the rounds), set every radiator
//!    back to its starting mode, then read the modes again to check.

use std::env;
use std::sync::{Arc, RwLock};
use std::time::Duration;

use ava_toolkit::device_message::RadiatorMode;
use radiator_toolkit::{masked_did, HeatzyClient};

const ALL_MODES: [RadiatorMode; 4] = [
    RadiatorMode::ECO,
    RadiatorMode::FRO,
    RadiatorMode::CFT,
    RadiatorMode::STOP,
];
const RESTORE_ATTEMPTS: u32 = 3;

/// Mode sent at a given round: the modes other than the starting one, in turn.
fn parse_mode(s: &str) -> RadiatorMode {
    match s.trim().to_uppercase().as_str() {
        "CFT" => RadiatorMode::CFT,
        "ECO" => RadiatorMode::ECO,
        "FRO" => RadiatorMode::FRO,
        "STOP" => RadiatorMode::STOP,
        other => panic!("Unknown mode {other} (expected CFT, ECO, FRO or STOP)"),
    }
}

fn target_mode(initial: RadiatorMode, round: usize) -> RadiatorMode {
    let others: Vec<RadiatorMode> = ALL_MODES.into_iter().filter(|m| *m != initial).collect();
    others[round % others.len()]
}

#[derive(Default)]
struct Stats {
    checks: u32,
    matches: u32,
    mismatches: u32,
    set_errors: u32,
    read_errors: u32,
}

async fn run_rounds(
    client: &HeatzyClient,
    dids: &[String],
    initial: &[RadiatorMode],
    rounds: usize,
    wait: Duration,
    stats: &mut Stats,
) {
    for round in 0..rounds {
        println!("\n=== Round {}/{} ===", round + 1, rounds);
        let mut sent: Vec<Option<RadiatorMode>> = Vec::new();
        for (did, &init) in dids.iter().zip(initial) {
            let target = target_mode(init, round);
            match client.set_mode(did, target).await {
                Ok(()) => {
                    println!("{} set {:?}", masked_did(did), target);
                    sent.push(Some(target));
                }
                Err(e) => {
                    stats.set_errors += 1;
                    println!("{} set {:?} -> ERROR {}", masked_did(did), target, e);
                    sent.push(None);
                }
            }
        }

        println!("Waiting {} s...", wait.as_secs());
        tokio::time::sleep(wait).await;

        for (did, target) in dids.iter().zip(&sent) {
            let Some(target) = target else { continue };
            stats.checks += 1;
            match client.get_mode(did).await {
                Ok(read) if read == *target => {
                    stats.matches += 1;
                    println!("{} read {:?} OK", masked_did(did), read);
                }
                Ok(read) => {
                    stats.mismatches += 1;
                    println!("{} read {:?} MISMATCH (expected {:?})", masked_did(did), read, target);
                }
                Err(e) => {
                    stats.read_errors += 1;
                    println!("{} read -> ERROR {}", masked_did(did), e);
                }
            }
        }
    }
}

/// Set every radiator back to its starting mode, retrying a few times. Returns false if one could not be restored.
async fn restore(client: &HeatzyClient, dids: &[String], initial: &[RadiatorMode]) -> bool {
    println!("\n=== Restore starting modes ===");
    let mut all_ok = true;
    for (did, &mode) in dids.iter().zip(initial) {
        let mut restored = false;
        for attempt in 1..=RESTORE_ATTEMPTS {
            match client.set_mode(did, mode).await {
                Ok(()) => {
                    println!("{} restored to {:?}", masked_did(did), mode);
                    restored = true;
                    break;
                }
                Err(e) => {
                    println!(
                        "{} restore to {:?} attempt {}/{} -> ERROR {}",
                        masked_did(did), mode, attempt, RESTORE_ATTEMPTS, e
                    );
                    tokio::time::sleep(Duration::from_secs(2)).await;
                }
            }
        }
        if !restored {
            all_ok = false;
            println!("!!! {} NOT RESTORED: set it to {:?} by hand", masked_did(did), mode);
        }
    }
    all_ok
}

#[tokio::main]
async fn main() {
    let var = |name: &str| env::var(name).unwrap_or_else(|_| panic!("Missing env var {name}"));
    let mut rounds = 3usize;
    let mut wait_secs = 5u64;
    let mut start: Option<Vec<RadiatorMode>> = None;
    let mut dids: Vec<String> = Vec::new();
    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--rounds" => rounds = args.next().and_then(|v| v.parse().ok()).expect("--rounds N"),
            "--wait" => wait_secs = args.next().and_then(|v| v.parse().ok()).expect("--wait SECS"),
            "--start" => {
                start = Some(args.next().expect("--start M1,M2,...").split(',').map(parse_mode).collect())
            }
            _ => dids.push(arg),
        }
    }
    if dids.is_empty() {
        eprintln!("Usage: heatzy_mode_roundtrip [--rounds N] [--wait SECS] <did> [<did> ...]");
        std::process::exit(2);
    }
    if let Some(start) = &start {
        if start.len() != dids.len() {
            eprintln!("--start needs one mode per DID ({} modes, {} DIDs)", start.len(), dids.len());
            std::process::exit(2);
        }
    }
    let wait = Duration::from_secs(wait_secs);

    let token = Arc::new(RwLock::new(env::var("HEATZY_TOKEN").unwrap_or_default()));
    let client = HeatzyClient::new(
        var("HEATZY_APP_ID"),
        var("HEATZY_USERNAME"),
        var("HEATZY_PASSWORD"),
        token,
    );

    // 1. Starting modes. Without all of them, nothing could be restored: send nothing.
    println!("=== Starting modes ===");
    let mut initial = Vec::new();
    for (i, did) in dids.iter().enumerate() {
        let read = client.get_mode(did).await;
        match (&start, read) {
            (Some(start), read) => {
                let read = read.map(|m| format!("{m:?}")).unwrap_or_else(|e| format!("ERROR {e}"));
                println!("{} start {:?} (given; Heatzy reads {})", masked_did(did), start[i], read);
                initial.push(start[i]);
            }
            (None, Ok(mode)) => {
                println!("{} start {:?}", masked_did(did), mode);
                initial.push(mode);
            }
            (None, Err(e)) => {
                println!("{} start -> ERROR {}", masked_did(did), e);
                eprintln!("Cannot read every starting mode: no command sent.");
                std::process::exit(1);
            }
        }
    }

    // 2. Rounds, interruptible with Ctrl-C (the restore still runs).
    let mut stats = Stats::default();
    tokio::select! {
        _ = run_rounds(&client, &dids, &initial, rounds, wait, &mut stats) => {}
        _ = tokio::signal::ctrl_c() => println!("\nInterrupted (Ctrl-C): restoring now."),
    }

    // 3. Restore, whatever happened above, then check.
    let restored = restore(&client, &dids, &initial).await;
    println!("Waiting {} s...", wait.as_secs());
    tokio::time::sleep(wait).await;
    for (did, &mode) in dids.iter().zip(&initial) {
        match client.get_mode(did).await {
            Ok(read) if read == mode => println!("{} read {:?} OK", masked_did(did), read),
            Ok(read) => println!("{} read {:?} (expected {:?}, Heatzy may be late)", masked_did(did), read, mode),
            Err(e) => println!("{} read -> ERROR {}", masked_did(did), e),
        }
    }

    println!(
        "\n=== Summary ===\nchecks: {}  matches: {}  mismatches: {}  set errors: {}  read errors: {}  restored: {}",
        stats.checks,
        stats.matches,
        stats.mismatches,
        stats.set_errors,
        stats.read_errors,
        if restored { "yes" } else { "NO" }
    );
    let reliable = stats.mismatches == 0 && stats.read_errors == 0 && stats.set_errors == 0 && stats.checks > 0;
    if !restored || !reliable {
        std::process::exit(1);
    }
}
