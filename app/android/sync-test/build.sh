#!/usr/bin/env bash
set -euo pipefail
src="$(cd "$(dirname "$0")" && pwd)"
native="$src/../app/src/main/kotlin/io/github/walkerkiller/coursive"
testsrc="$src/../app/src/test/kotlin/io/github/walkerkiller/coursive"
out="$1"
mkdir -p "$out/dex"
buildtools="$ANDROID_HOME/build-tools/35.0.0"
android="$ANDROID_HOME/platforms/android-35/android.jar"
maven=https://repo.maven.apache.org/maven2
curl -fsSL --retry 3 "$maven/junit/junit/4.13.2/junit-4.13.2.jar" -o "$out/junit.jar"
curl -fsSL --retry 3 "$maven/org/hamcrest/hamcrest-core/1.3/hamcrest-core-1.3.jar" -o "$out/hamcrest.jar"
components=(FolderDocumentPublication FolderObjectIndex BackupStaging LegacyStaging)
sources=() tests=() classes=()
for component in "${components[@]}"; do
  sources+=("$native/$component.kt")
  tests+=("$testsrc/${component}Test.kt")
  classes+=("io.github.walkerkiller.coursive.${component}Test")
done
kotlinc "${sources[@]}" "${tests[@]}" -cp "$out/junit.jar" -include-runtime -d "$out/unit.jar"
java -Xmx64m -cp "$out/unit.jar:$out/junit.jar:$out/hamcrest.jar" org.junit.runner.JUnitCore "${classes[@]}"
kotlinc "$src/GrantFixture.kt" "$native/FolderObjectIndex.kt" "$native/FolderDocumentPublication.kt" "$native/SyncFolderBridge.kt" -cp "$android" -include-runtime -d "$out/fixture.jar"
"$buildtools/d8" --min-api 29 --lib "$android" --output "$out/dex" "$out/fixture.jar"
"$buildtools/aapt2" link --manifest "$src/AndroidManifest.xml" -I "$android" -o "$out/unsigned.apk"
(cd "$out/dex" && zip -q "$out/unsigned.apk" classes*.dex)
"$buildtools/zipalign" -f 4 "$out/unsigned.apk" "$out/aligned.apk"
keytool -genkeypair -keystore "$out/test.jks" -storepass testfixture -keypass testfixture -alias fixture -dname CN=SyncFixture -keyalg RSA -validity 2
"$buildtools/apksigner" sign --ks "$out/test.jks" --ks-pass pass:testfixture --out "$out/fixture.apk" "$out/aligned.apk"
