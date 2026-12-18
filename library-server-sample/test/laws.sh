#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/../.."
export PATH="$PATH:$HOME/.elan/bin"
export ELAN_TOOLCHAIN="$(cat lean-toolchain)"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
elixirc -o "$out" library-server-sample/test/model.ex
elixir -pa "$out" -pa _build/test/lib/lynx/ebin -e '
{:ok, _} = Application.ensure_all_started(:lynx)
ExUnit.start()
Path.wildcard("library-server-sample/test/laws/*_test.exs") |> Enum.each(&Code.require_file/1)'
