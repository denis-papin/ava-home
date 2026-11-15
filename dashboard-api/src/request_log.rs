use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Instant;

use axum::extract::{MatchedPath, Request};
use axum::middleware::Next;
use axum::response::Response;
use commons_pg::sql_transaction::SQLDataSet;
use commons_pg::sql_transaction2::{SQLQueryBlock2, SQLTransaction2};
use log::{error, info, log, Level};

tokio::task_local! { static REQUEST_ID: u64; }
static NEXT_ID: AtomicU64 = AtomicU64::new(1);

pub async fn log_request(request: Request, next: Next) -> Response {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let method = request.method().clone();
    let route = request.extensions().get::<MatchedPath>().cloned();
    let route = route
        .as_ref()
        .map(MatchedPath::as_str)
        .unwrap_or("unmatched");
    let start = Instant::now();
    info!("request_id={id} HTTP start {method} {route}");
    let response = REQUEST_ID.scope(id, next.run(request)).await;
    let status = response.status();
    let level = if status.is_server_error() {
        Level::Error
    } else if status.is_client_error() {
        Level::Warn
    } else {
        Level::Info
    };
    log!(
        level,
        "request_id={id} HTTP end {method} {route} status={} duration_ms={}",
        status.as_u16(),
        start.elapsed().as_millis()
    );
    response
}

pub async fn read_sql(
    operation: &'static str,
    query: &SQLQueryBlock2,
    transaction: &mut SQLTransaction2<'_>,
) -> anyhow::Result<SQLDataSet> {
    let start = Instant::now();
    let result = query.execute(transaction).await;
    let duration_ms = start.elapsed().as_millis();
    let id = REQUEST_ID.try_with(|id| *id).unwrap_or(0);
    match &result {
        Ok(rows) => info!(
            "request_id={id} SQL {operation} success rows={} duration_ms={duration_ms}",
            rows.len()
        ),
        Err(_) => error!("request_id={id} SQL {operation} failed duration_ms={duration_ms}"),
    }
    result
}
