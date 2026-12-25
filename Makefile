contents := Bloodletter.app/Contents

.PHONY: app
app:
	mkdir -p $(contents)/MacOS $(contents)/Resources
	blood build -o $(contents)/MacOS/Bloodletter
	cp Info.plist $(contents)/
	@set -eu; \
	  tmp=$$(mktemp -d); \
	  trap 'rm -rf "$${tmp}"' EXIT; \
	  icon="$${tmp}/AppIcon.icon"; \
	  mkdir -p "$${icon}/Assets"; \
	  cp assets/icon.json "$${icon}/"; \
	  sips -z 1024 1024 assets/transparent.png --out "$${icon}/Assets/seal.png" >/dev/null; \
	  sips -z 1024 1024 -s format png assets/dark-icon.jpeg --out "$${icon}/Assets/dark.png" >/dev/null; \
	  xcrun actool "$${icon}" --compile "$(CURDIR)/$(contents)/Resources" --app-icon AppIcon \
	    --platform macosx --target-device mac --output-format human-readable-text \
	    --minimum-deployment-target "$$(plutil -extract LSMinimumSystemVersion raw Info.plist)" \
	    --output-partial-info-plist "$${tmp}/icons.plist"; \
	  /usr/libexec/PlistBuddy -c "Merge '$${tmp}/icons.plist'" $(contents)/Info.plist
	codesign --force --sign - Bloodletter.app

.PHONY: test
test:
	blood test
	@set -eu; \
	  tmp=$$(mktemp -d); \
	  trap 'rm -rf "$${tmp}"' EXIT; \
	  $(CC) -fobjc-arc -framework Foundation -lsqlite3 state.m state_tests.m \
	    -o "$${tmp}/state_tests"; \
	  "$${tmp}/state_tests" "$${tmp}/state.sqlite3"
