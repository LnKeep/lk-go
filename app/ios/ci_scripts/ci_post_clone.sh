#!/bin/sh
# Xcode Cloud post-clone hook: the runner starts with a bare checkout, so
# install Flutter (pinned to the version we build with locally) and generate
# the xcconfig files the Runner project includes.
set -e

FLUTTER_VERSION=3.44.6

# Cloud runners occasionally drop connections mid-download (a curl 35
# "connection reset" killed build 13), so every network-heavy step gets
# three attempts before the build fails.
retry() {
  n=1
  until "$@"; do
    if [ "$n" -ge 3 ]; then
      echo "retry: '$*' failed $n times — giving up" >&2
      return 1
    fi
    n=$((n + 1))
    echo "retry: '$*' failed — attempt $n of 3 in 10s" >&2
    sleep 10
  done
}

# A failed clone leaves a partial directory that would break the retry.
clone_flutter() {
  rm -rf "$HOME/flutter"
  git clone https://github.com/flutter/flutter.git --depth 1 \
    -b "$FLUTTER_VERSION" "$HOME/flutter"
}

retry clone_flutter
export PATH="$PATH:$HOME/flutter/bin"
# First flutter run downloads the Dart SDK — the step that hit the reset.
retry flutter --version

cd "$CI_PRIMARY_REPOSITORY_PATH/app"
retry flutter precache --ios
retry flutter pub get
flutter build ios --config-only --release
