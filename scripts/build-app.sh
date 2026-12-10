#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Builds Nido.app in Debug and in Release into App/build and checks both signatures: the only
# entitlements must be com.apple.security.virtualization and com.apple.security.device.audio-input (the
# microphone of a Linux VM given it, #25; plus, with Nido's provisioning profile, the USB passthrough
# entitlement and the identifiers it requires) and the Hardened Runtime flag must be set.
# (The DEBUG-only launch arguments are ignored in Release by AppEnvironment, see its unit tests.)
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo"

# The project sets ENABLE_HARDENED_RUNTIME = YES, but Xcode drops it for ad-hoc signatures
# ("Disabling hardened runtime with ad-hoc codesigning"), so the M2 build asks codesign for it
# explicitly (and again for the final seal below).
# Release is universal (arm64 and x86_64: NidoCore compiles for both, the APIs only Apple silicon has are
# behind #if arch(arm64)); Debug stays arm64. Hosted unit tests are built without these settings: library
# validation rejects an injected bundle without a Team ID.
entitlements="$(mktemp -t nido-entitlements)"
trap 'rm -f "$entitlements"' EXIT  # widened below, once the USB files exist

# NIDO_SIGN_IDENTITY (a keychain identity name or SHA-1, e.g. "Apple Development: …") signs with that
# identity instead of ad hoc. The checks below stay the same: one entitlement, Hardened Runtime.
signing=()
if [[ -n "${NIDO_SIGN_IDENTITY:-}" && "$NIDO_SIGN_IDENTITY" != "-" ]]; then
    signing=(CODE_SIGN_IDENTITY="$NIDO_SIGN_IDENTITY")
    # The package's resource bundle (Nido_NidoCore) has no signing settings of its own: Xcode signs it
    # automatically and without a team, which a named identity rejects. Sign every target manually, with
    # the identity's Team ID. The project itself signs ad hoc and names no team.
    signing+=(CODE_SIGN_STYLE=Manual)
    # The Team ID is the certificate's organizational unit: an "Apple Development: Name (ID)" identity
    # ends with a personal ID, not the team. A SHA-1 identity is looked up for its name first. The ID in
    # the name's trailing parentheses is the fallback ("Developer ID Application: Name (TEAMID)").
    identity_name="$NIDO_SIGN_IDENTITY"
    if [[ "$identity_name" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        identity_name="$(security find-identity -v -p codesigning |
            sed -n "s/.*$identity_name \"\(.*\)\"\$/\1/Ip" | head -n 1)" || identity_name=""
    fi
    team=""
    if [[ -n "$identity_name" ]]; then
        team="$(security find-certificate -c "$identity_name" -p 2>/dev/null |
            /usr/bin/openssl x509 -noout -subject -nameopt sep_multiline,sname 2>/dev/null |
            sed -n 's/^ *OU=//p' | head -n 1)" || team=""
    fi
    # An OU that is not a Team ID (a name, say) is no team: clear it so the fallback below runs.
    [[ "$team" =~ ^[A-Z0-9]{10}$ ]] || team=""
    if [[ -z "$team" && "$identity_name" =~ \(([A-Z0-9]{10})\)$ ]]; then
        team="${BASH_REMATCH[1]}"
    fi
    if [[ "$team" =~ ^[A-Z0-9]{10}$ ]]; then
        signing+=(DEVELOPMENT_TEAM="$team")
    fi
fi
# NIDO_FEED_URL (the appcast address, set by release.sh) becomes the build setting behind SUFeedURL;
# unset or empty keeps the project's empty default (no update feed).
if [[ -n "${NIDO_FEED_URL:-}" ]]; then
    signing+=(NIDO_FEED_URL="$NIDO_FEED_URL")
fi

gvproxy_id="io.gitlab.pichierri.Nido.gvproxy"
cli_id="io.gitlab.pichierri.Nido.cli"
agent_id="io.gitlab.pichierri.Nido.Agent"
sign_identity="-"
# A real identity also gets a secure timestamp (needed by notarization; it contacts Apple's server).
timestamp=()
if [[ -n "${NIDO_SIGN_IDENTITY:-}" && "$NIDO_SIGN_IDENTITY" != "-" ]]; then
    sign_identity="$NIDO_SIGN_IDENTITY"
    timestamp=(--timestamp)
fi

# USB passthrough (#14): the restricted entitlement com.apple.developer.accessory-access.usb comes
# with Nido's Developer ID provisioning profile, which stays with the account owner, outside the
# repository: NIDO_PROVISIONING_PROFILE, by default
# ~/Library/Application Support/Nido-build/Nido_Developer_ID.provisionprofile. The app embeds it only
# when every check below holds (a real identity whose certificate the profile lists, the profile's
# team and App ID, the entitlement, not expired); otherwise it is built without USB passthrough, as
# before. A profile that doesn't match would get the app killed at launch, so nothing is guessed.
app_id="io.gitlab.pichierri.Nido"
profile="${NIDO_PROVISIONING_PROFILE:-$HOME/Library/Application Support/Nido-build/Nido_Developer_ID.provisionprofile}"
usb_profile=""
usb_entitlements="$(mktemp -t nido-usb-entitlements)"
profile_plist="$(mktemp -t nido-profile)"
trap 'rm -f "$entitlements" "$usb_entitlements" "$profile_plist"' EXIT
if [[ "$sign_identity" != "-" && -f "$profile" ]]; then
    identity_sha="$(security find-identity -v -p codesigning |
        sed -n "s/^ *[0-9]*) \([0-9A-F]\{40\}\) \"\(.*\)\"\$/\1 \2/p" |
        awk -v id="$sign_identity" '$1 == id || substr($0, 42) == id { print $1; exit }')" || identity_sha=""
    if [[ -n "$identity_sha" ]] && security cms -D -i "$profile" > "$profile_plist" 2>/dev/null; then
        usb_team="$(/usr/bin/python3 -I - "$profile_plist" "$identity_sha" "$app_id" <<'PY'
import datetime, hashlib, plistlib, sys
profile = plistlib.load(open(sys.argv[1], "rb"))
sha, app_id = sys.argv[2].upper(), sys.argv[3]
team = (profile.get("TeamIdentifier") or [""])[0]
entitlements = profile.get("Entitlements", {})
certificates = {hashlib.sha1(der).hexdigest().upper() for der in profile.get("DeveloperCertificates", [])}
expires = profile.get("ExpirationDate")
if (team and entitlements.get("com.apple.application-identifier") == team + "." + app_id
        and entitlements.get("com.apple.developer.accessory-access.usb") is True
        and sha in certificates
        and expires is not None and expires > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)):
    print(team)
PY
)" || usb_team=""
        if [[ -n "$usb_team" ]]; then
            usb_profile="$profile"
            cat > "$usb_entitlements" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.application-identifier</key>
	<string>$usb_team.$app_id</string>
	<key>com.apple.developer.accessory-access.usb</key>
	<true/>
	<key>com.apple.developer.team-identifier</key>
	<string>$usb_team</string>
	<key>com.apple.security.device.audio-input</key>
	<true/>
	<key>com.apple.security.virtualization</key>
	<true/>
</dict>
</plist>
PLIST
        fi
    fi
    if [[ -z "$usb_profile" ]]; then
        echo "build-app: $profile doesn't match this signing identity: building without USB passthrough" >&2
    fi
fi
if [[ -n "$usb_profile" ]]; then
    echo "build-app: embedding $usb_profile (USB passthrough)"
fi

# The pinned gvproxy is downloaded and checked by fetch-gvproxy.sh, never at run time.
sh scripts/fetch-gvproxy.sh

# The command-line tool ships inside the app (Contents/Helpers/nido); ~/.local/bin/nido links to it.
# It is universal: one build per architecture, each slice copied away at once (SwiftPM's Xcode build
# system writes both to the same Products folder), then joined with lipo.
cli_binary=".build/universal/nido"
mkdir -p .build/universal
rm -f "$cli_binary"
cli_slices=()
for cli_arch in arm64 x86_64; do
    swift build -c release --product nido --arch "$cli_arch"
    slice=".build/universal/nido-$cli_arch"
    cp "$(swift build -c release --product nido --arch "$cli_arch" --show-bin-path)/nido" "$slice"
    cli_slices+=("$slice")
done
lipo -create "${cli_slices[@]}" -output "$cli_binary"
rm -f "${cli_slices[@]}"

# Spotlight skips folders named *.noindex: App/build is a link to App/build.noindex, so the
# development builds of Nido do not show up next to the installed app when searching for it.
if [[ ! -L App/build ]]; then
    rm -rf App/build
    ln -s build.noindex App/build
fi
mkdir -p App/build.noindex

check() {
    local configuration="$1"
    local app="App/build/Build/Products/$configuration/Nido.app"

    local archs="arm64"
    [[ "$configuration" == "Release" ]] && archs="arm64 x86_64"

    xcodebuild -project App/Nido.xcodeproj -scheme Nido -configuration "$configuration" \
        -derivedDataPath App/build build ARCHS="$archs" OTHER_CODE_SIGN_FLAGS=--options=runtime ${signing[@]+"${signing[@]}"}

    if [[ ! -d "$app" ]]; then
        echo "build-app: $app not found" >&2
        exit 1
    fi

    # Sparkle first (innermost code): the app is not sandboxed, so its XPC services are not needed; drop them
    # (and the dangling top-level link) before signing. Then Autoupdate, Updater.app and the framework, all with
    # Hardened Runtime and no entitlements, keeping the identifiers Sparkle ships with.
    local sparkle="$app/Contents/Frameworks/Sparkle.framework"
    if [[ ! -d "$sparkle" ]]; then
        echo "build-app: $configuration: $sparkle is missing" >&2
        exit 1
    fi
    rm -rf "$sparkle/Versions/B/XPCServices" "$sparkle/XPCServices"
    local sparkle_code
    for sparkle_code in "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app" "$sparkle"; do
        codesign --force --sign "$sign_identity" --options runtime ${timestamp[@]+"${timestamp[@]}"} "$sparkle_code"
    done

    # Helper: copy the pinned gvproxy into the app, sign it with Nido's identifier and Hardened Runtime and
    # no entitlements, then seal the app again keeping its own entitlements.
    mkdir -p "$app/Contents/Helpers"
    cp .build/gvproxy/gvproxy "$app/Contents/Helpers/gvproxy"
    # Check the copy against the pin again, right before signing it: nothing may have replaced the
    # file between fetch-gvproxy.sh and here (the Swift and Xcode builds ran in between).
    local pinned copied
    pinned="$(/usr/bin/plutil -extract sha256 raw -o - Resources/gvproxy/release.json)"
    copied="$(/usr/bin/shasum -a 256 "$app/Contents/Helpers/gvproxy" | /usr/bin/awk '{print $1}')"
    if [[ "$copied" != "$pinned" ]]; then
        echo "build-app: $configuration: the copied gvproxy does not match the pin (sha256 $copied, expected $pinned)" >&2
        exit 1
    fi
    codesign --force --sign "$sign_identity" --identifier "$gvproxy_id" --options runtime ${timestamp[@]+"${timestamp[@]}"} \
        "$app/Contents/Helpers/gvproxy"
    # Nido Agent (the helper that setup copies into a macOS guest): built and signed by build-agent.sh with
    # Nido's identity, Hardened Runtime and no entitlements, then shipped in Resources (inside out, before the seal).
    local agent_out agent_app
    agent_out="$(mktemp -d -t nido-agent)"
    agent_app="$(bash scripts/build-agent.sh "$sign_identity" "$agent_out" | tail -n 1)"
    rm -rf "$app/Contents/Resources/NidoAgent.app"
    mkdir -p "$app/Contents/Resources"
    ditto "$agent_app" "$app/Contents/Resources/NidoAgent.app"
    rm -rf "$agent_out"
    # The CLI is signed after gvproxy and before the app seal (inside out), with the virtualization and
    # microphone entitlements only (Resources/nido.entitlements).
    cp "$cli_binary" "$app/Contents/Helpers/nido"
    codesign --force --sign "$sign_identity" --identifier "$cli_id" --entitlements Resources/nido.entitlements \
        --options runtime ${timestamp[@]+"${timestamp[@]}"} "$app/Contents/Helpers/nido"
    # The seal: with the profile (USB passthrough), embedded and with its entitlements; otherwise the
    # entitlements the Xcode build gave the app (virtualization and microphone), and no profile.
    if [[ -n "$usb_profile" ]]; then
        cp "$usb_profile" "$app/Contents/embedded.provisionprofile"
        chmod 644 "$app/Contents/embedded.provisionprofile"
        codesign --force --sign "$sign_identity" --options runtime ${timestamp[@]+"${timestamp[@]}"} \
            --entitlements "$usb_entitlements" --preserve-metadata=identifier "$app"
    else
        rm -f "$app/Contents/embedded.provisionprofile"
        codesign --force --sign "$sign_identity" --options runtime ${timestamp[@]+"${timestamp[@]}"} \
            --preserve-metadata=entitlements,identifier "$app"
    fi

    # Entitlements: exactly the virtualization and microphone ones, set to true; with the profile, also
    # the USB passthrough one and the two identifiers the profile requires.
    codesign -d --entitlements - --xml "$app" > "$entitlements" 2>/dev/null
    local keys
    keys="$(plutil -convert json -o - "$entitlements" | /usr/bin/python3 -c \
        'import json,sys; d=json.load(sys.stdin); print(" ".join(sorted(k + "=" + json.dumps(v) for k, v in d.items())))')"
    local expected='com.apple.security.device.audio-input=true com.apple.security.virtualization=true'
    if [[ -n "$usb_profile" ]]; then
        expected="com.apple.application-identifier=\"$usb_team.$app_id\" com.apple.developer.accessory-access.usb=true com.apple.developer.team-identifier=\"$usb_team\" $expected"
    fi
    if [[ "$keys" != "$expected" ]]; then
        echo "build-app: $configuration: unexpected entitlements: '$keys' (expected '$expected')" >&2
        exit 1
    fi

    # Hardened Runtime: codesign -dv prints e.g. "CodeDirectory v=20500 size=... flags=0x10002(adhoc,runtime)".
    local flags
    flags="$(codesign -dv "$app" 2>&1 | grep -E '^CodeDirectory' || true)"
    if [[ "$flags" != *runtime* ]]; then
        echo "build-app: $configuration: Hardened Runtime missing: '$flags'" >&2
        exit 1
    fi

    # The helper: present, signed with Nido's identifier, Hardened Runtime, no entitlements.
    local helper="$app/Contents/Helpers/gvproxy"
    if [[ ! -f "$helper" ]]; then
        echo "build-app: $configuration: $helper is missing" >&2
        exit 1
    fi
    codesign --verify --strict "$helper"
    local helper_info
    helper_info="$(codesign -dv "$helper" 2>&1)"
    if [[ "$helper_info" != *"Identifier=$gvproxy_id"* ]]; then
        echo "build-app: $configuration: unexpected gvproxy identifier: '$helper_info'" >&2
        exit 1
    fi
    if ! grep -E '^CodeDirectory' <<<"$helper_info" | grep -q runtime; then
        echo "build-app: $configuration: Hardened Runtime missing on gvproxy" >&2
        exit 1
    fi
    if [[ -n "$(codesign -d --entitlements - --xml "$helper" 2>/dev/null)" ]]; then
        echo "build-app: $configuration: gvproxy has entitlements" >&2
        exit 1
    fi

    # The CLI: present, Nido's identifier, Hardened Runtime, exactly the virtualization and microphone entitlements.
    local cli="$app/Contents/Helpers/nido"
    if [[ ! -f "$cli" ]]; then
        echo "build-app: $configuration: $cli is missing" >&2
        exit 1
    fi
    codesign --verify --strict "$cli"
    local cli_info
    cli_info="$(codesign -dv "$cli" 2>&1)"
    if [[ "$cli_info" != *"Identifier=$cli_id"* ]]; then
        echo "build-app: $configuration: unexpected identifier for the nido command: '$cli_info'" >&2
        exit 1
    fi
    if ! grep -E '^CodeDirectory' <<<"$cli_info" | grep -q runtime; then
        echo "build-app: $configuration: Hardened Runtime missing on the nido command" >&2
        exit 1
    fi
    codesign -d --entitlements - --xml "$cli" > "$entitlements" 2>/dev/null
    local cli_keys
    cli_keys="$(plutil -convert json -o - "$entitlements" | /usr/bin/python3 -c \
        'import json,sys; d=json.load(sys.stdin); print(" ".join(sorted(k + "=" + json.dumps(v) for k, v in d.items())))')"
    local cli_expected='com.apple.security.device.audio-input=true com.apple.security.virtualization=true'
    if [[ "$cli_keys" != "$cli_expected" ]]; then
        echo "build-app: $configuration: unexpected entitlements for the nido command: '$cli_keys' (expected '$cli_expected')" >&2
        exit 1
    fi

    # Nido Agent: present, Nido's identifier, Hardened Runtime, no entitlements, strict signature.
    local agent="$app/Contents/Resources/NidoAgent.app"
    if [[ ! -d "$agent" ]]; then
        echo "build-app: $configuration: $agent is missing" >&2
        exit 1
    fi
    codesign --verify --strict --deep "$agent"
    local agent_info
    agent_info="$(codesign -dv "$agent" 2>&1)"
    if [[ "$agent_info" != *"Identifier=$agent_id"* ]]; then
        echo "build-app: $configuration: unexpected Nido Agent identifier: '$agent_info'" >&2
        exit 1
    fi
    if ! grep -E '^CodeDirectory' <<<"$agent_info" | grep -q runtime; then
        echo "build-app: $configuration: Hardened Runtime missing on Nido Agent" >&2
        exit 1
    fi
    if [[ -n "$(codesign -d --entitlements - --xml "$agent" 2>/dev/null)" ]]; then
        echo "build-app: $configuration: Nido Agent has entitlements" >&2
        exit 1
    fi

    # Every code in Frameworks and Helpers: Hardened Runtime. Sparkle: no entitlements at all, no XPC services.
    local code
    while IFS= read -r code; do
        if ! codesign -dv "$code" 2>&1 | grep -E '^CodeDirectory' | grep -q runtime; then
            echo "build-app: $configuration: Hardened Runtime missing on ${code#"$app"/}" >&2
            exit 1
        fi
    done < <(find "$app/Contents/Frameworks" "$app/Contents/Helpers" \( -name '*.framework' -o -name '*.app' -o -name Autoupdate -o -type f -perm -u+x \) -not -path '*/Versions/Current/*' -not -path '*/Headers/*' 2>/dev/null | sort -u)
    for code in "$sparkle" "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app"; do
        codesign --verify --strict "$code"
        if [[ -n "$(codesign -d --entitlements - --xml "$code" 2>/dev/null)" ]]; then
            echo "build-app: $configuration: ${code#"$app"/} has entitlements" >&2
            exit 1
        fi
    done
    if [[ -e "$sparkle/Versions/B/XPCServices" ]]; then
        echo "build-app: $configuration: Sparkle's XPCServices still present" >&2
        exit 1
    fi
    codesign --verify --deep --strict "$app"

    echo "build-app: OK – $app"
    echo "  Sparkle: Hardened Runtime, no entitlements, no XPCServices"
    echo "  helper: gvproxy ($gvproxy_id), Hardened Runtime, no entitlements"
    echo "  helper: NidoAgent.app ($agent_id), Hardened Runtime, no entitlements"
    echo "  helper: nido ($cli_id), Hardened Runtime, entitlements $cli_keys"
    echo "  entitlements: $keys"
    echo "  $flags"
}

check Debug
check Release
