#!/bin/sh
# Reusable Android APK packaging script (Slice A2).
# Usage: sh scripts/build-android-apk.sh <app_dir> [--abi arm64|x86_64|all] [--out path.apk] [--validation] [--inspect]
# --validation enables VK_LAYER_KHRONOS_validation and bundles
# libVkLayer_khronos_validation.so for each ABI. Supply Android Bionic
# validation layer builds via ODIN_ANDROID_VK_VALIDATION_LAYER (directory
# containing libVkLayer_khronos_validation.so or <abi>/libVkLayer_khronos_validation.so).
# Plain javac + d8 + aapt2 + zipalign + apksigner; no Gradle/Kotlin/AndroidX.
# Requires ODIN_ANDROID_NDK, Android SDK (ANDROID_SDK_ROOT / ANDROID_HOME or
# ~/Android/Sdk), a JDK (JAVA_HOME or javac/keytool on PATH), python3, readelf,
# and static FreeType + HarfBuzz archives from scripts/build-android-deps.sh
# (ODIN_ANDROID_FT_LIBS defaults to .android-deps). libfreetype.a includes
# libpng; final links add the NDK public libz.so via -lz.
set -eu

INVOKE_PWD=$PWD
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

usage() {
	cat >&2 <<'EOF'
usage: build-android-apk.sh <app_dir> [--abi arm64|x86_64|arm64,x86_64|all] [--out path.apk] [--manifest AndroidManifest.xml] [--validation] [--inspect]
EOF
	exit 2
}

abs_invoke() {
	case "$1" in
		/*) printf '%s' "$1" ;;
		*) printf '%s/%s' "$INVOKE_PWD" "$1" ;;
	esac
}

APP_DIR=
ABI=
OUT_APK=
MANIFEST_ARG=
VALIDATION=0
INSPECT_FLAG=
while [ $# -gt 0 ]; do
	case "$1" in
		--abi)
			[ $# -ge 2 ] || usage
			ABI=$2
			shift 2
			;;
		--abi=*) ABI=${1#--abi=}; shift ;;
		--out)
			[ $# -ge 2 ] || usage
			OUT_APK=$2
			shift 2
			;;
		--out=*) OUT_APK=${1#--out=}; shift ;;
		--manifest)
			[ $# -ge 2 ] || usage
			MANIFEST_ARG=$2
			shift 2
			;;
		--manifest=*) MANIFEST_ARG=${1#--manifest=}; shift ;;
		--validation) VALIDATION=1; shift ;;
		--inspect) INSPECT_FLAG="-define:CHIIB_INSPECT=true"; shift ;;
		-h|--help) usage ;;
		-*) echo "unknown option: $1" >&2; usage ;;
		*)
			[ -z "$APP_DIR" ] || usage
			APP_DIR=$1
			shift
			;;
	esac
done

[ -n "$APP_DIR" ] || usage
APP_DIR=$(abs_invoke "$APP_DIR")
[ -d "$APP_DIR" ] || { echo "app dir not found: $APP_DIR" >&2; exit 1; }
if [ -n "$OUT_APK" ]; then
	OUT_APK=$(abs_invoke "$OUT_APK")
else
	OUT_APK="$ROOT/build/$(basename -- "$APP_DIR").apk"
fi

if [ -n "$MANIFEST_ARG" ]; then
	MANIFEST_ARG=$(abs_invoke "$MANIFEST_ARG")
fi

# Locate optional chiib.json manifest (in app_dir or its parent project root).
CHIIB_JSON=
if [ -f "$APP_DIR/chiib.json" ]; then
	CHIIB_JSON="$APP_DIR/chiib.json"
elif [ -f "$(dirname -- "$APP_DIR")/chiib.json" ]; then
	CHIIB_JSON="$(dirname -- "$APP_DIR")/chiib.json"
fi

# If --abi was not explicitly passed, honor android.abis in chiib.json (else all).
if [ -z "$ABI" ] && [ -n "$CHIIB_JSON" ]; then
	ABI=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(",".join(d.get("android",{}).get("abis",[])))' "$CHIIB_JSON" 2>/dev/null || true)
fi
[ -n "$ABI" ] || ABI=all

ABIS=
for tok in $(printf '%s' "$ABI" | tr ',' ' '); do
	case "$tok" in
		arm64|arm64-v8a) ABIS="$ABIS arm64" ;;
		x86_64) ABIS="$ABIS x86_64" ;;
		all) ABIS="arm64 x86_64" ;;
		*) echo "unsupported --abi: $tok (use arm64, x86_64, arm64,x86_64, or all)" >&2; exit 1 ;;
	esac
done
ABIS=$(printf '%s\n' $ABIS | sort -u | tr '\n' ' ')

SDK=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}
[ -d "$SDK" ] || { echo "Android SDK not found: $SDK (install via Android Studio or set ANDROID_HOME)" >&2; exit 1; }
SDK=$(CDPATH= cd -- "$SDK" && pwd)

NDK=${ODIN_ANDROID_NDK:-${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}}
if [ -z "$NDK" ] && [ -d "$SDK/ndk" ]; then
	NDK=$(ls -d "$SDK"/ndk/* 2>/dev/null | sort -V | tail -n 1 || true)
fi
if [ -z "$NDK" ] && [ -d "$SDK/ndk-bundle" ]; then
	NDK="$SDK/ndk-bundle"
fi
[ -n "$NDK" ] && [ -d "$NDK" ] || { echo "Android NDK not found under $SDK/ndk (install NDK in Android Studio SDK Manager or set ANDROID_NDK_HOME)" >&2; exit 1; }
NDK=$(CDPATH= cd -- "$NDK" && pwd)
export ODIN_ANDROID_NDK="$NDK"

if [ -z "${JAVA_HOME:-}" ] && ! command -v javac >/dev/null 2>&1; then
	for cand in \
		"$HOME/android-studio/jbr" \
		/opt/android-studio/jbr \
		/usr/local/android-studio/jbr \
		/snap/android-studio/current/jbr \
		/var/lib/flatpak/app/com.google.AndroidStudio/current/active/files/extra/android-studio/jbr \
		"$HOME/.local/share/flatpak/app/com.google.AndroidStudio/current/active/files/extra/android-studio/jbr" \
		"/Applications/Android Studio.app/Contents/jbr/Contents/Home"; do
		if [ -x "$cand/bin/javac" ]; then
			JAVA_HOME=$cand
			break
		fi
	done
fi
if [ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/javac" ]; then
	PATH="$JAVA_HOME/bin:$PATH"
	export JAVA_HOME
fi
command -v javac >/dev/null 2>&1 || { echo "javac not found (install JDK 17/21 or set JAVA_HOME / chiib config --java-home)" >&2; exit 1; }
command -v keytool >/dev/null 2>&1 || { echo "keytool not found (set JAVA_HOME)" >&2; exit 1; }

ANDROID_JAR=$(ls -d "$SDK"/platforms/android-*/android.jar 2>/dev/null | sort -V | tail -n 1 || true)
[ -n "$ANDROID_JAR" ] && [ -f "$ANDROID_JAR" ] || { echo "no Android platform jar under $SDK/platforms" >&2; exit 1; }
BUILD_TOOLS=$(ls -d "$SDK"/build-tools/* 2>/dev/null | sort -V | tail -n 1 || true)
[ -n "$BUILD_TOOLS" ] && [ -x "$BUILD_TOOLS/aapt2" ] || { echo "no Android build-tools under $SDK/build-tools" >&2; exit 1; }
PATH="$BUILD_TOOLS:$SDK/platform-tools:$PATH"
export PATH

FT_LIBS=${ODIN_ANDROID_FT_LIBS:-$ROOT/.android-deps}
case "$FT_LIBS" in /*) ;; *) FT_LIBS="$INVOKE_PWD/$FT_LIBS" ;; esac
for abi in $ABIS; do
	libdir="$FT_LIBS/$abi"
	if [ ! -f "$libdir/libfreetype.a" ] || [ ! -f "$libdir/libharfbuzz.a" ]; then
		echo "missing Android FreeType/HarfBuzz archives in $libdir" >&2
		echo "run: ODIN_ANDROID_NDK=$NDK sh scripts/build-android-deps.sh" >&2
		exit 1
	fi
done

tmp=$(mktemp -d "${TMPDIR:-/tmp}/chiib-apk.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/classes" "$tmp/dex" "$tmp/lib" "$(dirname -- "$OUT_APK")"

echo "== Java host =="
JAVA_SRC="$ROOT/platform/android/java"
find "$JAVA_SRC" -name '*.java' | sort > "$tmp/java.list"
javac --release 11 -classpath "$ANDROID_JAR" -d "$tmp/classes" @"$tmp/java.list"
find "$tmp/classes" -name '*.class' | sort > "$tmp/class.list"
d8 --min-api 34 --lib "$ANDROID_JAR" --output "$tmp/dex" $(cat "$tmp/class.list")

echo "== Native libraries =="
for abi in $ABIS; do
	case "$abi" in
		arm64)
			target=linux_arm64
			abi_dir=arm64-v8a
			;;
		x86_64)
			target=linux_amd64
			abi_dir=x86_64
			;;
	esac
	libdir="$FT_LIBS/$abi"
	outdir="$tmp/lib/$abi_dir"
	mkdir -p "$outdir"
	so="$outdir/libchiib_app.so"
	validation_flag=
	if [ "$VALIDATION" = 1 ]; then
		validation_flag="-define:CHIIB_ANDROID_VALIDATION=true"
	fi
	odin build "$APP_DIR" -collection:chiib="$ROOT" \
		-target:"$target" -subtarget:android -minimum-os-version:34 \
		-build-mode:shared -no-entry-point $validation_flag $INSPECT_FLAG \
		-extra-linker-flags:"-L$libdir -lz" -out:"$so"
	needed=$(readelf -d "$so" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')
	for lib in $needed; do
		case "$lib" in
			libandroid.so|libjnigraphics.so|libnativewindow.so|liblog.so|libdl.so|libm.so|libc.so|libz.so) ;;
			*)
				echo "unexpected NEEDED library in $abi libchiib_app.so: $lib" >&2
				exit 1
				;;
		esac
	done
	case "$needed" in
		*wayland*|*fontconfig*|*freetype.so*|*harfbuzz.so*|*vulkan.so*|*c++*|*stdc++*)
			echo "forbidden NEEDED dependency in $abi libchiib_app.so: $needed" >&2
			exit 1
			;;
	esac
	echo "$abi: $(echo $needed | tr '\n' ' ')"
	if [ "$VALIDATION" = 1 ]; then
		layer=
		if [ -n "${ODIN_ANDROID_VK_VALIDATION_LAYER:-}" ]; then
			for cand in "$ODIN_ANDROID_VK_VALIDATION_LAYER/$abi/libVkLayer_khronos_validation.so" "$ODIN_ANDROID_VK_VALIDATION_LAYER/$abi_dir/libVkLayer_khronos_validation.so" "$ODIN_ANDROID_VK_VALIDATION_LAYER/libVkLayer_khronos_validation.so"; do
				if [ -f "$cand" ]; then layer=$cand; break; fi
			done
		fi
		if [ -z "$layer" ]; then
			echo "validation layer not found for $abi; set ODIN_ANDROID_VK_VALIDATION_LAYER to a directory with <abi>/libVkLayer_khronos_validation.so" >&2
			exit 1
		fi
		# Reject host/glibc layers accidentally pointed at by the caller.
		layer_needed=$(readelf -d "$layer" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')
		case "$layer_needed" in
			*ld-linux*|*libstdc++*|*libgcc_s*)
				echo "validation layer for $abi is not an Android/Bionic build: $layer ($layer_needed)" >&2
				exit 1
				;;
		esac
		cp "$layer" "$outdir/libVkLayer_khronos_validation.so"
		echo "$abi: bundled validation layer $(basename -- "$layer")"
	fi
done

echo "== APK packaging =="
MIN_SDK=34
TARGET_SDK=34
VER_CODE=1
VER_NAME=1.0
MANIFEST_FROM_JSON=
if [ -n "$CHIIB_JSON" ]; then
	eval "$(python3 - "$CHIIB_JSON" <<'PY'
import json, os, shlex, sys
d = json.load(open(sys.argv[1]))
a = d.get("android", {})
if a.get("min_sdk"): print("MIN_SDK=" + str(int(a["min_sdk"])))
if a.get("target_sdk"): print("TARGET_SDK=" + str(int(a["target_sdk"])))
if a.get("version_code"): print("VER_CODE=" + str(int(a["version_code"])))
if a.get("version_name"): print("VER_NAME=" + shlex.quote(str(a["version_name"])))
if a.get("manifest"):
    p = a["manifest"]
    if not os.path.isabs(p):
        p = os.path.join(os.path.dirname(os.path.abspath(sys.argv[1])), p)
    print("MANIFEST_FROM_JSON=" + shlex.quote(p))
PY
	)"
fi

MANIFEST=
if [ -n "$MANIFEST_ARG" ] && [ -f "$MANIFEST_ARG" ]; then
	MANIFEST="$MANIFEST_ARG"
elif [ -n "$MANIFEST_FROM_JSON" ] && [ -f "$MANIFEST_FROM_JSON" ]; then
	MANIFEST="$MANIFEST_FROM_JSON"
elif [ -f "$APP_DIR/AndroidManifest.xml" ]; then
	MANIFEST="$APP_DIR/AndroidManifest.xml"
elif [ -f "$(dirname -- "$APP_DIR")/android/AndroidManifest.xml" ]; then
	MANIFEST="$(dirname -- "$APP_DIR")/android/AndroidManifest.xml"
fi
if [ -z "$MANIFEST" ]; then
	MANIFEST="$tmp/AndroidManifest.xml"
	cat > "$MANIFEST" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="org.chiib.app">
	<application android:label="Chiib" android:enableOnBackInvokedCallback="true"
		android:theme="@android:style/Theme.DeviceDefault.NoActionBar"
		android:extractNativeLibs="true">
		<activity android:name="org.chiib.ChiibActivity" android:exported="true"
			android:windowSoftInputMode="adjustResize"
			android:configChanges="orientation|screenSize|screenLayout|smallestScreenSize|keyboard|keyboardHidden|navigation|density|uiMode">
			<intent-filter>
				<action android:name="android.intent.action.MAIN"/>
				<category android:name="android.intent.category.LAUNCHER"/>
			</intent-filter>
		</activity>
	</application>
</manifest>
XML
fi

aapt2 link -o "$tmp/base.apk" -I "$ANDROID_JAR" --manifest "$MANIFEST" \
	--min-sdk-version "$MIN_SDK" --target-sdk-version "$TARGET_SDK" --version-code "$VER_CODE" --version-name "$VER_NAME"
python3 - "$tmp/base.apk" "$tmp/dex/classes.dex" "$tmp/lib" "$APP_DIR/assets" $ABIS <<'PY'
import os, sys, zipfile
apk, dex, libroot, assets = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
abis = sys.argv[5:]
with zipfile.ZipFile(apk, "a", zipfile.ZIP_DEFLATED) as z:
    z.write(dex, "classes.dex")
    for abi in abis:
        abi_dir = "arm64-v8a" if abi == "arm64" else "x86_64"
        d = os.path.join(libroot, abi_dir)
        for name in sorted(os.listdir(d)):
            if name.endswith(".so"):
                z.write(os.path.join(d, name), "lib/" + abi_dir + "/" + name)
    if os.path.isdir(assets):
        for root, _dirs, files in os.walk(assets):
            for name in sorted(files):
                full = os.path.join(root, name)
                rel = os.path.relpath(full, assets)
                arc = "assets/" + rel.replace(os.sep, "/")
                # Media assets stay uncompressed for AAsset_openFileDescriptor64.
                stored = os.path.splitext(name)[1].lower() in (".webm", ".mp4", ".mkv")
                z.write(full, arc, compress_type=zipfile.ZIP_STORED if stored else zipfile.ZIP_DEFLATED)
PY
zipalign -p -f 4 "$tmp/base.apk" "$tmp/unaligned.apk"

KEYSTORE="$FT_LIBS/debug.keystore"
if [ ! -f "$KEYSTORE" ]; then
	mkdir -p "$(dirname -- "$KEYSTORE")"
	keytool -genkeypair -keystore "$KEYSTORE" -alias androiddebugkey \
		-storepass android -keypass android \
		-dname "CN=Android Debug,O=Android,C=US" -keyalg RSA -keysize 2048 -validity 10000 \
		> "$tmp/keytool.log" 2>&1
fi
apksigner sign --ks "$KEYSTORE" --ks-key-alias androiddebugkey \
	--ks-pass pass:android --key-pass pass:android \
	--min-sdk-version 34 --out "$OUT_APK" "$tmp/unaligned.apk"
echo "built APK: $OUT_APK"
