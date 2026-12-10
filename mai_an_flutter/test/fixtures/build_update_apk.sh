#!/bin/sh
# Build the offline APK for mac_companion_interop_test.dart with JDK 17
# and Android SDK Platform 35 and Build Tools 35.0.0 under ANDROID_HOME.
# Each run creates a fresh test signing key and discards it afterwards.
set -eu

output=${1:?Pass the output APK path}
tools="${ANDROID_HOME:?Set ANDROID_HOME to the Android SDK}/build-tools/35.0.0"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cat > "$work/AndroidManifest.xml" <<'XML'
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="com.mitsakopoulos.maianlab.mai_an_lab"
    android:versionCode="2" android:versionName="0.0.2">
    <uses-sdk android:minSdkVersion="24" android:targetSdkVersion="35"/>
    <application android:hasCode="false" android:testOnly="true"
        android:label="Mai An update interop test"/>
</manifest>
XML

# Store the asset uncompressed so the download must resume beyond 1 MiB.
mkdir "$work/assets"
dd if=/dev/zero of="$work/assets/resume.bin" bs=65536 count=20 2>/dev/null
printf 'Mai An interop fixture end\n' >> "$work/assets/resume.bin"
"$tools/aapt2" link -I "$ANDROID_HOME/platforms/android-35/android.jar" \
    --manifest "$work/AndroidManifest.xml" -A "$work/assets" -0 bin -o "$work/unsigned.apk"
"$tools/zipalign" 4 "$work/unsigned.apk" "$work/aligned.apk"

MAIAN_FIXTURE_PASSWORD=$(openssl rand -hex 24)
export MAIAN_FIXTURE_PASSWORD
keytool -genkeypair -keystore "$work/key.p12" -storetype PKCS12 \
    -storepass:env MAIAN_FIXTURE_PASSWORD -keyalg RSA -keysize 2048 \
    -validity 36500 -alias fixture -dname 'CN=Mai An update interop test'
"$tools/apksigner" sign --ks "$work/key.p12" --ks-pass env:MAIAN_FIXTURE_PASSWORD \
    --out "$work/update.apk" "$work/aligned.apk"
"$tools/apksigner" verify "$work/update.apk"
cp "$work/update.apk" "$output"
