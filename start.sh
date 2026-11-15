#!/usr/bin/env bash
set -e

cd -- "$(dirname -- "$0")"
export AVA_CLUSTER_PROFILE="${AVA_CLUSTER_PROFILE:-ava_home_01}"

gnome-terminal --working-directory="$PWD" -- cargo run -p radiator-api
gnome-terminal --working-directory="$PWD" -- cargo run -p dashboard-api
gnome-terminal --working-directory="$PWD/re-dashboard" -- npm run dev
