#!/bin/bash
# Builds the Windows companion app. Needs Go 1.24 or newer, and works on any system.
set -e; cd "$(dirname "$0")/pc"
go vet ./... && go test ./... >/dev/null
sed -n 's/^\tversion = "\(.*\)"/\1/p' main.go > ../PC_VERSION  # read by the update check, from the newest release
go run ./res "$(cat ../PC_VERSION)"  # the icon and version details
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "-s -w -H windowsgui" -o ../dist/wifi-congestion-pc.exe .
ls -l ../dist/wifi-congestion-pc.exe
