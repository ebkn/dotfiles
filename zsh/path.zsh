export PATH="$PATH:/usr/local/sbin"

# Homebrew's supply-chain settings, in a file the init scripts read too.
source "$DOTFILES/bin/init/homebrew-env.sh"

# User-local scripts PATH and VOLTA_HOME are set in .zshenv

# $OSTYPE, not `uname`: zsh sets it itself, so the branch costs no process on
# every shell start (zsh/README.md).
case "$OSTYPE" in
  darwin* )
    # Homebrew
    export PATH="/opt/homebrew/bin:$PATH"

    # Homebrew's curl ahead of /usr/bin/curl: the system one (SecureTransport,
    # LibreSSL 3.3.6) negotiates plain X25519, this one X25519MLKEM768, so a
    # token sent today cannot be decrypted later by a quantum computer. It is
    # keg-only, never linked into /opt/homebrew/bin. macOS's own tools call
    # /usr/bin/curl by absolute path and are unaffected. Pinned by
    # zsh/path.test.zsh.
    export PATH="/opt/homebrew/opt/curl/bin:$PATH"

    # Node.js
    # Use $(<file) instead of $(cat file) to avoid fork.
    export NVM_DIR="$HOME/.nvm"
    NODE_DEFAULT="versions/node/v$(<"$NVM_DIR/alias/default")"
    export PATH="$PATH:$NVM_DIR/$NODE_DEFAULT/bin" # this requires $ nvm alias default vX.Y.Z
    # Appended to MANPATH (it used to be assigned $PATH by mistake, and never
    # exported). Empty, the leading ":" keeps man's default search path first.
    export MANPATH="$MANPATH:$NVM_DIR/$NODE_DEFAULT/share/man"
    NODE_PATH=$NVM_DIR/$NODE_DEFAULT/lib/node_modules
    export NODE_PATH=${NODE_PATH:A}

    # Go
    export GOPATH=$HOME/go
    export PATH="$PATH:$GOPATH/bin"
    export PATH="$PATH:$GOPATH/bin/darwin_arm64"
    export GO111MODULE=on

    # Android
    export ANDROID_HOME=$HOME/Library/Android/sdk
    export PATH="$PATH:$ANDROID_HOME/tools"
    export PATH="$PATH:$ANDROID_HOME/tools/bin"
    export PATH="$PATH:$ANDROID_HOME/platform-tools"
    export PATH="$PATH:$ANDROID_HOME/cmdline-tools/latest/bin"
    export ANDROID_SDK=$ANDROID_HOME

    # Deno
    export PATH="$PATH:$HOME/.deno/bin"

    # Dart,Flutter
    export PATH="$PATH:$HOME/dart-sdk/bin"
    export PATH="$PATH:$HOME/flutter/bin"
    export PATH="$PATH:$HOME/flutter/.pub-cache/bin"
    export PATH="$PATH:$HOME/.pub-cache/bin"
    export FLUTTER_ROOT=$HOME/flutter
    export PUB_CACHE=$HOME/.pub-cache

    # protobuf
    export PATH="$PATH:$HOME/protoc-3.6.1-osx-x86_64/bin"

    # Swift
    export SOURCEKIT_TOOLCHAIN_PATH=/Library/Developer/Toolchains/swift-latest.xctoolchain

    # Rust
    export PATH="$PATH:$HOME/.cargo/env"

    # llvm
    export PATH="$PATH:/usr/local/opt/llvm/bin"

    # Java
    export PATH="$PATH:/usr/local/opt/openjdk/bin"

    # gcloud
    export CLOUDSDK_PYTHON=python3

    # kubernetes
    export PATH="$PATH:${KREW_ROOT:-$HOME/.krew}/bin"

    # Docker
    [ -f "$HOME/.docker/init-zsh.sh" ] && source "$HOME/.docker/init-zsh.sh" # Added by Docker Desktop

    # Python
    # Rye
    export PATH="$PATH:$HOME/.rye/shims"

    # LM Studio CLI (lms)
    export PATH="$PATH:$HOME/.cache/lm-studio/bin"

    # opencode
    export PATH="$PATH:$HOME/.opencode/bin"
  ;;

  linux* )
    # Linuxbrew (Homebrew on Linux)
    export PATH="/home/linuxbrew/.linuxbrew/sbin:/home/linuxbrew/.linuxbrew/bin:$PATH"
    export PATH="$HOME/.linuxbrew/sbin:$HOME/.linuxbrew/bin:$PATH"
    export PATH="$PATH:$HOME/hub-linux-arm64-2.6.0/bin/hub"

    # Go
    export GOPATH=$HOME/go
    export PATH="$PATH:$GOPATH/bin"
    export GO111MODULE=on
  ;;
esac

# Volta PATH is set in .zshenv (needed by non-interactive shells)
