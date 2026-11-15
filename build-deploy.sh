#!/usr/bin/env bash
set -e

cd -- "$(dirname -- "$0")"
git pull --rebase
cargo build --release -p radiator-api -p dashboard-api

sudo systemctl restart radiator-api dashboard-api re-dashboard
