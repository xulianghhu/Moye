#!/bin/bash
set -euo pipefail

export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"
cd "$SRCROOT/../../engine"
target_dir="$SRCROOT/../build/rust"
if [[ "$PLATFORM_NAME" == macosx ]]; then
  name=libmoye_bridge.dylib
  destination="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
else
  name=libmoye_bridge.a
  destination="$BUILT_PRODUCTS_DIR"
fi

inputs=()
for arch in $ARCHS; do
  case "$PLATFORM_NAME:$arch" in
    macosx:arm64) target=aarch64-apple-darwin ;;
    macosx:x86_64) target=x86_64-apple-darwin ;;
    iphoneos:arm64) target=aarch64-apple-ios ;;
    iphonesimulator:arm64) target=aarch64-apple-ios-sim ;;
    iphonesimulator:x86_64) target=x86_64-apple-ios ;;
    *) echo "error: Unsupported Moye target $PLATFORM_NAME:$arch" >&2; exit 1 ;;
  esac
  cargo build --release --locked -p moye-bridge --target-dir "$target_dir" --target "$target"
  inputs+=("$target_dir/$target/release/$name")
done

mkdir -p "$destination"
if [[ ${#inputs[@]} == 1 ]]; then
  cp "${inputs[0]}" "$destination/$name"
else
  xcrun lipo -create "${inputs[@]}" -output "$destination/$name"
fi
if [[ "$PLATFORM_NAME" == macosx ]]; then
  xcrun install_name_tool -id "@rpath/$name" "$destination/$name"
  if [[ "${CODE_SIGNING_ALLOWED:-YES}" == YES ]]; then
    codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$destination/$name"
  fi
fi
