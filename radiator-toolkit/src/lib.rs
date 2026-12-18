use std::sync::{Arc, RwLock};
use std::time::Duration;

use anyhow::anyhow;
use ava_toolkit::device_message::RadiatorMode;
use log::info;
use reqwest::header;
use serde::Deserialize;

/// Maximum time allowed for a whole Heatzy HTTP call (connect, send, read response).
const HEATZY_HTTP_TIMEOUT: Duration = Duration::from_secs(30);

/// Keep only the last four characters of a device ID in logs.
pub fn masked_did(did: &str) -> String {
    let suffix = match did.char_indices().rev().nth(4) {
        Some((index, ch)) => &did[index + ch.len_utf8()..],
        None => "",
    };
    format!("***{suffix}")
}

fn heatzy_http_client() -> reqwest::Result<reqwest::Client> {
    reqwest::Client::builder()
        .timeout(HEATZY_HTTP_TIMEOUT)
        .build()
}

#[derive(Clone, Debug)]
pub struct HeatzyClient {
    application_id: String,
    username: String,
    password: String,
    token: Arc<RwLock<String>>,
}

impl HeatzyClient {
    pub fn new(
        application_id: impl Into<String>,
        username: impl Into<String>,
        password: impl Into<String>,
        token: Arc<RwLock<String>>,
    ) -> Self {
        Self {
            application_id: application_id.into(),
            username: username.into(),
            password: password.into(),
            token,
        }
    }

    pub fn current_token(&self) -> anyhow::Result<String> {
        let guard = self
            .token
            .read()
            .map_err(|_| anyhow!("Cannot read current Heatzy token"))?;
        Ok(guard.clone())
    }

    pub async fn set_mode(&self, did: &str, mode: RadiatorMode) -> anyhow::Result<()> {
        let current_token = self.current_token()?;

        info!("Using existing Heatzy token for control API call");
        match self
            .set_mode_with_token(&current_token, did, mode)
            .await
        {
            Ok(()) => Ok(()),
            Err(HeatzyCallError::HttpStatus { status, body }) if should_relogin(status, &body) => {
                info!("🔄 Reconnecting to Heatzy to refresh token");
                info!(
                    "Heatzy token rejected with status {} and body [{}], trying login before retrying command",
                    status, body
                );
                let refreshed_token = self.refresh_token().await?;

                self.set_mode_with_token(&refreshed_token, did, mode)
                    .await
                    .map_err(|e| anyhow!("Heatzy error after relogin: {}", e))
            }
            Err(e) => Err(anyhow!("Heatzy error: {}", e)),
        }
    }

    /// Read the mode currently applied on the radiator, as reported by Heatzy.
    pub async fn get_mode(&self, did: &str) -> anyhow::Result<RadiatorMode> {
        let body = self.get_device_data(did).await?;
        parse_device_data_mode(&body)
    }

    /// Raw JSON body of `GET /app/devdata/{did}/latest` (for diagnostics).
    pub async fn get_device_data(&self, did: &str) -> anyhow::Result<String> {
        let current_token = self.current_token()?;

        let body = match self.get_latest_data_with_token(&current_token, did).await {
            Ok(body) => body,
            Err(HeatzyCallError::HttpStatus { status, body }) if should_relogin(status, &body) => {
                info!("🔄 Reconnecting to Heatzy to refresh token");
                info!(
                    "Heatzy token rejected with status {} and body [{}], trying login before reading mode",
                    status, body
                );
                let refreshed_token = self.refresh_token().await?;
                self.get_latest_data_with_token(&refreshed_token, did)
                    .await
                    .map_err(|e| anyhow!("Heatzy error after relogin: {}", e))?
            }
            Err(e) => return Err(anyhow!("Heatzy error: {}", e)),
        };

        Ok(body)
    }

    /// Log in again and store the new token in the shared state.
    async fn refresh_token(&self) -> anyhow::Result<String> {
        let refreshed_token = self.login().await?;
        {
            let mut guard = self
                .token
                .write()
                .map_err(|_| anyhow!("Cannot update Heatzy token"))?;
            *guard = refreshed_token.clone();
        }
        info!("Heatzy token refreshed in memory");
        Ok(refreshed_token)
    }

    async fn get_latest_data_with_token(
        &self,
        heatzy_token: &str,
        did: &str,
    ) -> Result<String, HeatzyCallError> {
        let url = format!("https://euapi.gizwits.com/app/devdata/{}/latest", did);

        let mut custom_header = header::HeaderMap::new();
        custom_header.insert(
            header::USER_AGENT,
            header::HeaderValue::from_static("reqwest"),
        );
        custom_header.insert(
            "X-Gizwits-Application-Id",
            self.application_id.parse().unwrap(),
        );
        custom_header.insert("X-Gizwits-User-token", heatzy_token.parse().unwrap());

        let client = heatzy_http_client().map_err(HeatzyCallError::Request)?;
        let response = client
            .get(url)
            .headers(custom_header)
            .send()
            .await
            .map_err(|err| HeatzyCallError::Request(err.without_url()))?;

        let status = response.status();
        let body = response
            .text()
            .await
            .unwrap_or_else(|_| "<unreadable response body>".to_string());
        if status.is_success() {
            Ok(body)
        } else {
            Err(HeatzyCallError::HttpStatus {
                status,
                body: body.trim().replace(did, &masked_did(did)),
            })
        }
    }

    async fn set_mode_with_token(
        &self,
        heatzy_token: &str,
        did: &str,
        mode: RadiatorMode,
    ) -> Result<(), HeatzyCallError> {
        let h_mode = match mode {
            RadiatorMode::CFT => 0,
            RadiatorMode::ECO => 1,
            RadiatorMode::FRO => 2,
            RadiatorMode::STOP => 3,
        };

        let data = serde_json::json!({
            "attrs": {
                "mode": h_mode
            }
        });

        let url = format!("https://euapi.gizwits.com/app/control/{}", did);

        let mut custom_header = header::HeaderMap::new();
        custom_header.insert(
            header::USER_AGENT,
            header::HeaderValue::from_static("reqwest"),
        );
        custom_header.insert(
            header::CONTENT_TYPE,
            header::HeaderValue::from_static("application/json"),
        );
        custom_header.insert(
            "X-Gizwits-Application-Id",
            self.application_id.parse().unwrap(),
        );
        custom_header.insert("X-Gizwits-User-token", heatzy_token.parse().unwrap());

        let client = heatzy_http_client().map_err(HeatzyCallError::Request)?;
        let response = client
            .post(url)
            .headers(custom_header)
            .json(&data)
            .send()
            .await
            .map_err(|err| HeatzyCallError::Request(err.without_url()))?;

        if response.status().is_success() {
            Ok(())
        } else {
            let status = response.status();
            let body = response
                .text()
                .await
                .unwrap_or_else(|_| "<unreadable response body>".to_string());
            Err(HeatzyCallError::HttpStatus {
                status,
                body: if did.is_empty() {
                    body.trim().to_owned()
                } else {
                    body.trim().replace(did, &masked_did(did))
                },
            })
        }
    }

    async fn login(&self) -> anyhow::Result<String> {
        let url = "https://euapi.gizwits.com/app/login";
        let body = serde_json::json!({
            "username": self.username,
            "password": self.password,
        });
        let redacted_body = serde_json::json!({
            "username": "***",
            "password": "***",
        });

        let mut custom_header = header::HeaderMap::new();
        custom_header.insert(
            header::USER_AGENT,
            header::HeaderValue::from_static("reqwest"),
        );
        custom_header.insert(
            header::CONTENT_TYPE,
            header::HeaderValue::from_static("application/json"),
        );
        custom_header.insert(
            "X-Gizwits-Application-Id",
            self.application_id.parse().unwrap(),
        );

        info!("🔐 Heatzy relogin request");
        info!("Heatzy relogin URL: {}", url);
        info!(
            "Heatzy relogin headers: User-Agent=reqwest, Content-Type=application/json, X-Gizwits-Application-Id={}",
            self.application_id
        );
        info!("Heatzy relogin body: {}", redacted_body);

        #[derive(Debug, Deserialize)]
        struct LoginResponse {
            token: String,
        }

        let client = heatzy_http_client()?;
        let response = client
            .post(url)
            .headers(custom_header)
            .json(&body)
            .send()
            .await?;

        if !response.status().is_success() {
            let status = response.status();
            let response_body = response
                .text()
                .await
                .unwrap_or_else(|_| "<unreadable response body>".to_string());
            return Err(anyhow!(
                "Heatzy login failed with status {} body {}",
                status,
                response_body.trim()
            ));
        }

        let login_response: LoginResponse = response.json().await?;
        Ok(login_response.token)
    }
}

/// Extract `attr.mode` from a Heatzy `devdata/{did}/latest` response.
///
/// Depending on the device generation, the mode is a number (0..3) or a short code
/// (`cft`, `eco`, `fro`, `stop`).
/// Pilote v4 (`Pilote_Soc_C3`) also reports `cft1` / `cft2` (comfort minus 1 / 2 °C):
/// the radiator heats, so they are read as CFT.
fn parse_device_data_mode(body: &str) -> anyhow::Result<RadiatorMode> {
    let data: serde_json::Value = serde_json::from_str(body)
        .map_err(|e| anyhow!("Invalid Heatzy device data: {}", e))?;
    let mode = data
        .get("attr")
        .and_then(|attr| attr.get("mode"))
        .ok_or_else(|| anyhow!("Missing attr.mode in Heatzy device data"))?;

    if let Some(code) = mode.as_u64() {
        return match code {
            0 => Ok(RadiatorMode::CFT),
            1 => Ok(RadiatorMode::ECO),
            2 => Ok(RadiatorMode::FRO),
            3 => Ok(RadiatorMode::STOP),
            _ => Err(anyhow!("Unknown Heatzy mode [{}]", code)),
        };
    }

    match mode.as_str().map(|m| m.trim().to_lowercase()).as_deref() {
        Some("cft" | "cft1" | "cft2") => Ok(RadiatorMode::CFT),
        Some("eco") => Ok(RadiatorMode::ECO),
        Some("fro") => Ok(RadiatorMode::FRO),
        Some("stop") => Ok(RadiatorMode::STOP),
        _ => Err(anyhow!("Unknown Heatzy mode [{}]", mode)),
    }
}

/// Gizwits `error_code` returned when the device is not connected to the cloud.
const GIZWITS_DEVICE_OFFLINE: u64 = 9042;

/// Read the Gizwits `error_code` from an error response body, if any.
fn gizwits_error_code(body: &str) -> Option<u64> {
    serde_json::from_str::<serde_json::Value>(body)
        .ok()?
        .get("error_code")?
        .as_u64()
}

/// True when a 4xx answer may come from an expired token, so a relogin is worth trying.
///
/// A device that is offline also answers 4xx (400, `error_code` 9042): the token is
/// fine there, and a relogin would only replay a command that fails the same way.
fn should_relogin(status: reqwest::StatusCode, body: &str) -> bool {
    status.is_client_error() && gizwits_error_code(body) != Some(GIZWITS_DEVICE_OFFLINE)
}

enum HeatzyCallError {
    Request(reqwest::Error),
    HttpStatus {
        status: reqwest::StatusCode,
        body: String,
    },
}

impl std::fmt::Display for HeatzyCallError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            HeatzyCallError::Request(e) if e.is_timeout() => write!(
                f,
                "no response from Heatzy after {}s: {}",
                HEATZY_HTTP_TIMEOUT.as_secs(),
                e
            ),
            HeatzyCallError::Request(e) => write!(f, "request error: {}", e),
            HeatzyCallError::HttpStatus { status, body } => {
                if body.is_empty() {
                    write!(f, "status {}", status)
                } else {
                    write!(f, "status {} body {}", status, body)
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{masked_did, parse_device_data_mode, should_relogin};
    use ava_toolkit::device_message::RadiatorMode;
    use reqwest::StatusCode;

    #[test]
    fn offline_device_does_not_trigger_relogin() {
        let body = r#"{"error_message":"device offline!","error_code":9042,"detail_message":null}"#;
        assert!(!should_relogin(StatusCode::BAD_REQUEST, body));
    }

    #[test]
    fn other_client_errors_trigger_relogin() {
        let body = r#"{"error_message":"token invalid!","error_code":9004}"#;
        assert!(should_relogin(StatusCode::BAD_REQUEST, body));
        assert!(should_relogin(StatusCode::UNAUTHORIZED, ""));
        assert!(should_relogin(StatusCode::FORBIDDEN, "<html>not json</html>"));
        assert!(!should_relogin(StatusCode::INTERNAL_SERVER_ERROR, ""));
    }

    #[test]
    fn device_data_mode_supports_numeric_codes() {
        let parse = |m: u64| parse_device_data_mode(&format!(r#"{{"attr":{{"mode":{m}}}}}"#));
        assert_eq!(parse(0).unwrap(), RadiatorMode::CFT);
        assert_eq!(parse(1).unwrap(), RadiatorMode::ECO);
        assert_eq!(parse(2).unwrap(), RadiatorMode::FRO);
        assert_eq!(parse(3).unwrap(), RadiatorMode::STOP);
        assert!(parse(7).is_err());
    }

    #[test]
    fn device_data_mode_supports_text_codes() {
        let parse = |m: &str| parse_device_data_mode(&format!(r#"{{"attr":{{"mode":"{m}"}}}}"#));
        assert_eq!(parse("cft").unwrap(), RadiatorMode::CFT);
        assert_eq!(parse("cft1").unwrap(), RadiatorMode::CFT);
        assert_eq!(parse("cft2").unwrap(), RadiatorMode::CFT);
        assert_eq!(parse("ECO").unwrap(), RadiatorMode::ECO);
        assert_eq!(parse("fro").unwrap(), RadiatorMode::FRO);
        assert_eq!(parse("stop").unwrap(), RadiatorMode::STOP);
        assert!(parse("boost").is_err());
    }

    #[test]
    fn device_data_mode_rejects_missing_mode() {
        assert!(parse_device_data_mode(r#"{"attr":{}}"#).is_err());
        assert!(parse_device_data_mode("not json").is_err());
    }

    #[test]
    fn logs_only_show_a_suffix_for_long_device_ids() {
        assert_eq!(masked_did("example1234"), "***1234");
        assert_eq!(masked_did("1234"), "***");
        assert_eq!(masked_did(""), "***");
    }
}
