#!/usr/bin/env bash
# Source this file to put the HarmonyOS command-line toolchain, its bundled Node.js
# and the JDK used for signing on your PATH:
#
#   source scripts/env.sh
#
# The toolchain is installed outside the project so build caches never mix with
# source files. Override HARMONYOS_CLI_HOME if you move it.

export HARMONYOS_CLI_HOME="${HARMONYOS_CLI_HOME:-$HOME/.local/opt/harmonyos/command-line-tools}"
export DEVECO_SDK_HOME="${DEVECO_SDK_HOME:-$HARMONYOS_CLI_HOME/sdk}"
export DEVECO_NODE_HOME="${DEVECO_NODE_HOME:-$HARMONYOS_CLI_HOME/tool/node}"
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21}"

export PATH="$HARMONYOS_CLI_HOME/bin:$DEVECO_SDK_HOME/default/openharmony/toolchains:$DEVECO_NODE_HOME/bin:$JAVA_HOME/bin:$PATH"
