use std::env;
use std::net::SocketAddr;
use std::process::exit;

use axum::http::Method;
use axum::middleware;
use axum::routing::post;
use axum::Router;
use common_config::conf_reader::{read_config, read_env};
use common_config::properties::{get_prop_pg_connect_string, get_prop_value, set_prop_values};
use commons_error::*;
use log::{error, info, warn};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, RwLock};
use std::time::Duration;
use tower_http::cors::{Any, CorsLayer};

mod api;
mod tracking;

#[tokio::main]
async fn main() {
    // 1) Logging initialization.
    env::set_var(
        "RUST_LOG",
        env::var_os("RUST_LOG").unwrap_or_else(|| "info".into()),
    );
    const PROJECT_CODE: &str = "radiator-api";
    const VAR_NAME: &str = "AVA_ENV";

    // 2) Load service configuration from AVA config system.
    let o_config_file = read_env(VAR_NAME);
    let props = read_config(
        PROJECT_CODE,
        &o_config_file,
        &Some("AVA_CLUSTER_PROFILE".to_string()),
    );
    let log_file = props.get("log.file").map(std::path::Path::new);
    if let Err(err) = tracking::init_logger(log_file) {
        eprintln!("Cannot initialize radiator-api logging ({log_file:?}): {err}");
        exit(1);
    }
    set_prop_values(props);
    info!("Starting AVA radiator-api 0.1.0");

    let port = read_props_or_die("server.port")
        .parse::<u16>()
        .unwrap_or(30055);

    // 3) Build shared app state consumed by request handlers.
    let (db_url, _) = match get_prop_pg_connect_string() {
        Ok(v) => v,
        Err(e) => {
            log_error!("💣 Cannot read database properties: {}", e);
            exit(-64);
        }
    };

    let app_state = api::AppState {
        db_url,
        heatzy_application_id: read_props_or_die("heatzy.application.id"),
        heatzy_token: Arc::new(RwLock::new(read_props_or_die("heatzy.token"))),
        heatzy_username: read_props_or_die("heatzy.username"),
        heatzy_password: read_props_or_die("heatzy.password"),
        heatzy_last_sync: Arc::new(Mutex::new(HashMap::new())),
        heatzy_sync_interval: Duration::from_secs(heatzy_sync_interval_secs()),
    };

    let cors = CorsLayer::new()
        .allow_methods([Method::GET, Method::POST, Method::OPTIONS])
        .allow_origin(Any)
        .allow_headers(Any);

    // 4) Start HTTP server with business endpoints.
    let app = Router::new()
        .route("/radiator/:room", post(api::set_radiator_mode))
        .route("/update-radiator", post(api::update_radiator))
        .with_state(app_state)
        .layer(middleware::from_fn(tracking::track_request))
        .layer(cors);

    let addr = SocketAddr::from(([0, 0, 0, 0], port));
    let listener = tokio::net::TcpListener::bind(addr).await.unwrap();
    info!("radiator-api listening on {}", addr);
    axum::serve(listener, app).await.unwrap();
}

/// Delay between two reads of a radiator's real mode on Heatzy (default: one hour).
fn heatzy_sync_interval_secs() -> u64 {
    const DEFAULT_SECS: u64 = 3600;
    match get_prop_value("heatzy.sync.interval.secs") {
        Ok(value) => value.trim().parse().unwrap_or_else(|_| {
            log_warn!(
                "⚠️ Invalid heatzy.sync.interval.secs [{}], using {}s",
                value,
                DEFAULT_SECS
            );
            DEFAULT_SECS
        }),
        Err(_) => DEFAULT_SECS,
    }
}

fn read_props_or_die(property_name: &str) -> String {
    match get_prop_value(property_name) {
        Ok(value) => value,
        Err(e) => {
            log_error!("💣 {}", e);
            panic!("Cannot find property [{}]", property_name);
        }
    }
}
