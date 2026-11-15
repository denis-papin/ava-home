use axum::extract::Path as AxumPath;
use axum::extract::Query;
use axum::http::{Method, StatusCode};
use std::collections::HashMap;
use std::net::SocketAddr;
use std::process::exit;
use std::sync::atomic::{AtomicBool, Ordering};

use axum::routing::{get, post};
use axum::Json;
use axum::Router;
use common_config::conf_reader::{read_config, read_env};
use common_config::properties::{get_prop_pg_connect_string, get_prop_value, set_prop_values};
use log::{error, info, warn};
use tower_http::cors::{Any, CorsLayer};

use crate::clairdelune_api::{
    get_heating_plan, get_heating_plan_by_room, get_room_temperature_by_mode,
    RoomTemperatureByModeQuery,
};
use crate::dao::get_current_regulation_map;
use crate::dao_db::RadiatorStatus;
use commons_pg::sql_transaction2::init_db_pool2;

use crate::dao_db::build_current_temp_context;

mod clairdelune_api;
mod dao;
mod dao_db;
mod request_log;

type HttpError = (StatusCode, String);

fn server_error(operation: &str, cause: anyhow::Error) -> HttpError {
    error!("{operation}: {cause:#}");
    (StatusCode::INTERNAL_SERVER_ERROR, operation.to_owned())
}

async fn index2_data() -> Result<Json<HashMap<String, String>>, HttpError> {
    build_dashboard_context()
        .await
        .map(Json)
        .map_err(|e| server_error("Unable to load dashboard data", e))
}

async fn heating_plan() -> Result<Json<clairdelune_api::HeatingPlanResponse>, HttpError> {
    get_heating_plan()
        .await
        .map(Json)
        .map_err(|e| server_error("Unable to load heating plan", e))
}

async fn heating_plan_by_room(
) -> Result<Json<clairdelune_api::HeatingPlanByRoomResponse>, HttpError> {
    get_heating_plan_by_room()
        .await
        .map(Json)
        .map_err(|e| server_error("Unable to load heating plan by room", e))
}

async fn room_temperature_by_mode(
    Query(params): Query<RoomTemperatureByModeQuery>,
) -> Result<Json<clairdelune_api::RoomTemperatureByModeResponse>, HttpError> {
    get_room_temperature_by_mode(&params)
        .await
        .map(Json)
        .map_err(|e| {
            let message = e.to_string();
            if message.contains("Unknown room")
                || message.contains("valid ISO")
                || message.contains("earlier than")
            {
                (StatusCode::BAD_REQUEST, message)
            } else {
                server_error("Unable to load temperature history", e)
            }
        })
}

async fn index2_radiator(
    AxumPath(room): AxumPath<String>,
    Json(payload): Json<RadiatorStatus>,
) -> Result<Json<serde_json::Value>, (StatusCode, String)> {
    let base_url = get_optional_prop_value("radiator-api.base-url")
        .unwrap_or_else(|| "http://127.0.0.1:30055".to_string());
    let url = format!("{}/radiator/{}", base_url.trim_end_matches('/'), room);

    let client = reqwest::Client::new();
    let response = client.post(url).json(&payload).send().await.map_err(|e| {
        error!("Radiator command for {room:?} failed: {}", e.without_url());
        (
            StatusCode::BAD_GATEWAY,
            "Cannot reach radiator-api".to_owned(),
        )
    })?;

    let status = response.status();
    let response_text = response.text().await.map_err(|e| {
        error!(
            "Cannot read radiator-api response for {room:?}: {}",
            e.without_url()
        );
        (
            StatusCode::BAD_GATEWAY,
            "Cannot read radiator-api response".to_owned(),
        )
    })?;

    if !status.is_success() {
        if status.is_client_error() {
            warn!("Radiator command for {room:?} rejected by radiator-api: {status}");
        } else {
            error!("Radiator command for {room:?} failed on radiator-api: {status}");
        }
        return Err((
            StatusCode::BAD_GATEWAY,
            format!("radiator-api returned {}: {}", status, response_text),
        ));
    }

    let json_body: serde_json::Value = serde_json::from_str(&response_text).map_err(|e| {
        error!("Invalid radiator-api response for {room:?}: {e}");
        (
            StatusCode::BAD_GATEWAY,
            format!("Invalid JSON returned by radiator-api: {}", e),
        )
    })?;

    info!(
        "Radiator command accepted for room {room:?}, mode {:?}",
        payload.mode
    );
    Ok(Json(json_body))
}

fn get_optional_prop_value(prop_name: &str) -> Option<String> {
    get_prop_value(prop_name).ok()
}

async fn build_dashboard_context() -> anyhow::Result<HashMap<String, String>> {
    static PLAN_UNAVAILABLE: AtomicBool = AtomicBool::new(false);
    let mut context = build_current_temp_context().await?;
    match get_current_regulation_map().await {
        Ok(reg_map) => {
            if PLAN_UNAVAILABLE.swap(false, Ordering::Relaxed) {
                info!("Heating plan available again");
            }
            context.insert("tc_salon".to_string(), reg_map.2.tc_salon_1.to_string());
            context.insert("tc_bureau".to_string(), reg_map.2.tc_bureau.to_string());
            context.insert("tc_chambre".to_string(), reg_map.2.tc_chambre_1.to_string());
            context.insert("tc_couloir".to_string(), reg_map.2.tc_couloir.to_string());
        }
        Err(e) => {
            if !PLAN_UNAVAILABLE.swap(true, Ordering::Relaxed) {
                warn!("Dashboard has no target temperatures: {e:#}");
            }
        }
    }
    Ok(context)
}

#[tokio::main]
async fn main() {
    const PROGRAM_NAME: &str = "DASH - The Ava Home Dashboard API";
    const PROJECT_CODE: &str = "dashboard-api";
    const VAR_NAME: &str = "AVA_ENV";
    let o_config_file = read_env(VAR_NAME);
    let props = read_config(
        PROJECT_CODE,
        &o_config_file,
        &Some("AVA_CLUSTER_PROFILE".to_string()),
    );
    set_prop_values(props);

    let log_config = get_prop_value("log4rs.config").unwrap_or_else(|e| {
        eprintln!("Cannot configure dashboard logging: {e}");
        exit(1);
    });
    if let Err(e) = log4rs::init_file(&log_config, Default::default()) {
        eprintln!("Cannot initialize dashboard logging using {log_config}: {e}");
        exit(-59);
    }

    let port = get_prop_value("server.port")
        .and_then(|v| Ok(v.parse::<u16>()?))
        .unwrap_or_else(|e| {
            error!("Invalid server.port: {e}");
            exit(1)
        });

    // Init DB pool
    let (connect_string, db_pool_size) = match get_prop_pg_connect_string() {
        Ok(x) => x,
        Err(e) => {
            error!("{:?}", e);
            exit(-64);
        }
    };

    if init_db_pool2(&connect_string, db_pool_size).await.is_err() {
        error!("Dashboard startup aborted: PostgreSQL pool unavailable");
        exit(-64);
    }

    let cors = CorsLayer::new()
        .allow_methods([
            Method::GET,
            Method::POST,
            Method::OPTIONS,
            Method::PATCH,
            Method::DELETE,
        ])
        .allow_origin(Any)
        .allow_headers(Any);

    // Build our application with some routes
    let base_url = format!("/{}", PROJECT_CODE);
    let key_routes = Router::new()
        .route("/index/data", get(index2_data))
        .route("/index/radiator/:room", post(index2_radiator))
        .route("/index2/data", get(index2_data))
        .route("/index2/radiator/:room", post(index2_radiator))
        .route("/heating_plan", get(heating_plan))
        .route("/heating_plan_by_room", get(heating_plan_by_room))
        .route("/room_temperature_by_mode", get(room_temperature_by_mode))
        .layer(cors);

    let app = Router::new().nest(&base_url, key_routes)
        .layer(axum::middleware::from_fn(request_log::log_request));

    let addr = SocketAddr::from(([0, 0, 0, 0], port));
    let listener = tokio::net::TcpListener::bind(addr)
        .await
        .unwrap_or_else(|e| {
            error!("Cannot listen on {addr}: {e}");
            exit(1)
        });
    info!("{PROGRAM_NAME} listening on {addr}");
    if let Err(e) = axum::serve(listener, app).await {
        error!("Dashboard HTTP server stopped: {e}");
        exit(1);
    }

    info!("🏁 End {}", PROGRAM_NAME);
}
