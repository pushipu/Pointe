.PHONY: build build-release test test-l10n test-headless icon provision-tinyasr provision-tinyasr-universal dist dist-universal dmg dmg-universal notarize install clean help

help:
	@echo "build                       — compile debug Pointe binary"
	@echo "build-release               — compile release Pointe binary"
	@echo "test                        — run PointeCore SwiftPM unit tests"
	@echo "test-l10n                   — verify key & format-specifier parity across all 14 locales"
	@echo "test-headless               — run test-l10n, SwiftPM tests, and isolated --check-standalone"
	@echo "icon                        — regenerate Resources/AppIcon.icns from Resources/AppIcon-source.png"
	@echo "provision-tinyasr           — build host-arch libtinyasr.dylib + VAD + tinypar + default en-ru-uk model"
	@echo "provision-tinyasr-universal — build universal (arm64 + x86_64) libtinyasr.dylib + VAD + tinypar"
	@echo "dist                        — build and sign dist/Pointe.app for host arch (POINTE_SIGN_IDENTITY or ad-hoc '-')"
	@echo "dist-universal              — build and sign universal (arm64 + x86_64) dist/Pointe.app"
	@echo "dmg                         — build dist/Pointe.app, dist/Pointe-<ver>.dmg, and .zip + .sha256"
	@echo "dmg-universal               — build universal (arm64 + x86_64) .app, .dmg, .zip + .sha256"
	@echo "notarize                    — submit & staple dist/Pointe.app (requires NOTARY_PROFILE)"
	@echo "install                     — copy dist/Pointe.app into /Applications/Pointe.app"
	@echo "clean                       — remove .build and dist"

build:
	swift build --disable-sandbox --jobs 2

build-release:
	swift build --disable-sandbox -c release --jobs 2

test-l10n:
	python3 scripts/test-localization.py

test:
	nice -n 15 swift test --disable-sandbox --jobs 2

test-headless: test-l10n build test
	.build/debug/Pointe --check-standalone

icon:
	python3 scripts/make-icon.py

provision-tinyasr:
	python3 scripts/provision-tinyasr.py

provision-tinyasr-universal:
	python3 scripts/provision-tinyasr.py --universal --runtime-only

dist:
	python3 scripts/package-app.py --config release

dist-universal:
	python3 scripts/package-app.py --config release --universal

dmg:
	python3 scripts/package-app.py --config release --dmg --zip

dmg-universal:
	python3 scripts/package-app.py --config release --universal --dmg --zip

notarize:
	@set -eu; \
	: "$${NOTARY_PROFILE:?Set NOTARY_PROFILE to your notarytool keychain profile}"; \
	codesign --verify --deep --strict dist/Pointe.app; \
	tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; \
	ditto -c -k --keepParent dist/Pointe.app "$$tmp/Pointe.zip"; \
	xcrun notarytool submit "$$tmp/Pointe.zip" --keychain-profile "$$NOTARY_PROFILE" --wait; \
	xcrun stapler staple dist/Pointe.app; \
	xcrun stapler validate dist/Pointe.app; \
	spctl -a -t exec -v dist/Pointe.app

install:
	@test -d dist/Pointe.app || (echo "Run 'make dist' first" && exit 1)
	rm -rf /Applications/Pointe.app
	cp -R dist/Pointe.app /Applications/Pointe.app
	@echo "Installed /Applications/Pointe.app"

clean:
	rm -rf .build dist
