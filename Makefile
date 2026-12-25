# Viky-voice — dev entry points. `make <target>` from the project root.
# build.sh stays as the full release/bundle pipeline; this is the thin dev layer.

.PHONY: bridge build run test check check-static check-format check-swift check-swift-imports check-swift-lint test-swift-imports app studio studio-check dmg develop release site site-publish clean

BRIDGE_SCRIPT := ../viky-engine/scripts/build-rust-bridge.sh

build: bridge
	swift build --explicit-target-dependency-import-check error

bridge:
	@test -f $(BRIDGE_SCRIPT) || { echo "error: $(BRIDGE_SCRIPT) not found; check out a viky-engine branch that carries the Rust bridge beside Voice" >&2; exit 1; }
	bash $(BRIDGE_SCRIPT)

# Run the test suite.
test: bridge
	swift test --force-resolved-versions --explicit-target-dependency-import-check error --no-parallel

check: check-static check-format check-swift test-swift-imports test

check-format:
	git ls-files -z --cached --others --exclude-standard '*.swift' | xargs -0 swift format lint --strict

check-swift: bridge
	python3 scripts/check-swift-source.py

check-swift-imports: bridge
	python3 scripts/check-swift-source.py imports

test-swift-imports:
	python3 scripts/test-swift-imports.py

check-swift-lint:
	python3 scripts/check-swift-source.py lint

check-static:
	git ls-files -z '*.sh' | xargs -0 shellcheck
	xmllint --noout --nonet site/appcast.xml
	plutil -lint entitlements.plist
	python3 scripts/check-references.py

# Re-sign the debug binary with the stable identity from .env when present. Keychain item
# ACLs and TCC grants are keyed to the code signature — an ad-hoc binary gets a NEW identity
# every rebuild, so macOS re-prompts for API-key access (and resets mic/paste grants) each
# time. One stable identity = one "Always Allow", then silence.
run: build
	@if [ -f .env ]; then \
		. ./.env; \
		if [ -n "$$SIGN_IDENTITY" ] && [ "$$SIGN_IDENTITY" != "-" ]; then \
			codesign --force --sign "$$SIGN_IDENTITY" .build/debug/VikyVoice; \
		fi; \
	fi
	.build/debug/VikyVoice

# Full pipeline: release build + .app bundle assembly + Sparkle embed + codesign.
app:
	./build.sh

studio:
	./Tools/WidgetStudio/run.sh

studio-check:
	./Tools/WidgetStudio/run.sh --check-only

# Distributable drag-to-install DMG (builds the .app first). Signing/notarization from .env.
dmg: app
	./scripts/make-dmg.sh

# Build and install into /Applications, then relaunch. Kills the running app first —
# a dictation in flight is lost, so don't run mid-take.
develop: app
	@echo "==> installing (kills the running app — any dictation in flight is lost)"
	pkill -x VikyVoice || true
	rsync -a --delete build/Viky-voice.app/ /Applications/Viky-voice.app/
	touch /Applications/Viky-voice.app
	codesign --verify --deep --strict /Applications/Viky-voice.app
	open -a Viky-voice

# Full release: preflight, DMG, appcast, GitHub Releases and Pages.
release:
	./scripts/release.sh

site:
	cd site/web && pnpm install --frozen-lockfile && pnpm build

site-publish: site
	./scripts/publish-site.sh

clean:
	rm -rf .build build
