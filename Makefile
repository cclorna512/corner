SHELL := /bin/sh
BUILD := .build
ARCH := $(shell uname -m)
TARGET := $(ARCH)-apple-macosx14.0
CFLAGS := -O2 -Wall -Wextra -Werror -target $(TARGET) -ISources
SWIFTFLAGS := -j 2 -whole-module-optimization -parse-as-library -target $(TARGET) -swift-version 6 -module-cache-path $(BUILD)/ModuleCache -import-objc-header Sources/Proc.h
ASSETS := Agent_Corner_Plush_Assets
CORE := $(wildcard Sources/*.swift)
C_INPUTS := Makefile Sources/Proc.c Sources/Proc.h
APP_SOURCES := $(wildcard App/*.swift)

.PHONY: probe clean
probe: $(BUILD)/probe
	$<

$(BUILD):
	mkdir -p $@

# Exported inputs have fixed timestamps. A Rosetta build can also leave
# newer Intel files in a native build folder. Compare the resolved target,
# C flags, executable command and source contents in the same record.
.PHONY: changed
shell_quote = '$(subst ','"'"',$(1))'
record = { printf '\# %s\n' $(call shell_quote,$(TARGET)) $(call shell_quote,$(CFLAGS)) \
    $(call shell_quote,$(strip $(2))); shasum -a 256 $(1); }
changed = $(if $(wildcard $(BUILD)/$(1)),\
    $(shell $(call record,$(2),$(3)) | cmp -s - "$(BUILD)/$(1).sha256" || echo changed))

$(BUILD)/Proc.o: $(C_INPUTS) $(call changed,Proc.o,$(C_INPUTS)) | $(BUILD)
	@$(call record,$(C_INPUTS)) > "$@.sha256.tmp"
	clang $(CFLAGS) -c Sources/Proc.c -o $@
	@mv "$@.sha256.tmp" "$@.sha256"

# Every executable links Proc.o. Track its inputs too, even for builds
# within the same timestamp tick. Snapshot before compiling and publish
# only on success. Each parallel target owns its own input record.
# Arguments are the output name, source files and compiler command.
define executable
$(BUILD)/$(1): $(2) $(BUILD)/Proc.o $(call changed,$(1),$(C_INPUTS) $(2),$(3))
	@$(call record,$(C_INPUTS) $(2),$(3)) > "$$@.sha256.tmp"
	$(strip $(3)) $(2) $(BUILD)/Proc.o -o $$@
	@mv "$$@.sha256.tmp" "$$@.sha256"
endef
c_binary = $(eval $(call executable,$(1),$(2),clang $(CFLAGS)))
swift_binary = $(eval $(call executable,$(1),$(CORE) $(2),swiftc $(SWIFTFLAGS) $(3)))

$(call c_binary,probe,Tests/Probe.c)
$(call c_binary,benchmark,Tests/Benchmark.c)
$(call swift_binary,tests,$(wildcard Tests/*.swift))
$(call swift_binary,WorkerTiming,Tools/WorkerTiming.swift,-O)
$(call swift_binary,SamplerCost,Tools/SamplerCost.swift,-O)
$(call swift_binary,AgentCorner,$(APP_SOURCES),-O)
$(call swift_binary,Preview,$(APP_SOURCES) Tests/Example.swift,-O -D PREVIEW)
$(call swift_binary,render,Tools/Render.swift Tests/Example.swift)
$(call swift_binary,smoke,Tools/Smoke.swift)
$(call swift_binary,WindowCheck,Tools/WindowCheck.swift Tests/Example.swift)
$(call swift_binary,PearlPreview,Tools/PearlPreview.swift)
$(call swift_binary,MotionPreview,Tools/MotionPreview.swift)
$(call swift_binary,CloudIcon,App/CloudMark.swift Tools/CloudIcon.swift)

clean:
	rm -rf $(BUILD)

.PHONY: test
test: $(BUILD)/tests
	$<

.PHONY: benchmark
benchmark: $(BUILD)/benchmark $(BUILD)/WorkerTiming
	$(BUILD)/benchmark
	$(BUILD)/WorkerTiming --build-cost

.PHONY: sampler-cost app-cost
sampler-cost: $(BUILD)/SamplerCost
	$<

DURATION ?= 600
app-cost: $(BUILD)/SamplerCost
	$< --app $(DURATION)

.DEFAULT_GOAL := app
APP := Build/Agent Corner.app
PREVIEW := Build/Agent Corner Preview.app
APP_ICON := App/AgentCorner.icns
EXTRA_SPRITES := $(foreach tint,rose buttercup pistachio lagoon blueberry,$(wildcard Plush_10/Plush.xcassets/ac_*_$(tint)_*.imageset/*.png))
RESOURCES := $(APP_ICON) $(addprefix $(ASSETS)/,Frames.json Plush.png Quiet.png) App/Pearl/Pearl-light.svg App/Pearl/Pearl-dark.svg App/Meadow.png $(EXTRA_SPRITES)

define bundle
	test $(words $(EXTRA_SPRITES)) -eq 20
	mkdir -p "$1/Contents/MacOS" "$1/Contents/Resources"
	cp App/Info.plist "$1/Contents/Info.plist"
	/usr/libexec/PlistBuddy -c "Add :CornerBuildID string $$(shasum -a 256 "$2" | cut -c1-12)" "$1/Contents/Info.plist"
	cp $(RESOURCES) $3 "$1/Contents/Resources/"
	cp "$2" "$1/Contents/MacOS/AgentCorner.new"
	mv -f "$1/Contents/MacOS/AgentCorner.new" "$1/Contents/MacOS/AgentCorner"
	plutil -lint "$1/Contents/Info.plist"
	test "$$(plutil -extract LSUIElement raw -expect bool "$1/Contents/Info.plist")" = true
	cmp "$(APP_ICON)" "$1/Contents/Resources/$$(plutil -extract CFBundleIconFile raw -expect string "$1/Contents/Info.plist")"
	test -x "$1/Contents/MacOS/AgentCorner"
	test "$$(ls -1 "$1/Contents/Resources" | wc -l)" -eq $(words $(RESOURCES) $3)
endef

.PHONY: app run preview pearl pearl-light pearl-dark meadow
app: $(BUILD)/AgentCorner
	$(call bundle,$(APP),$<)

run: app
	open "$(APP)"

preview-app: $(BUILD)/Preview
	$(call bundle,$(PREVIEW),$<,$(ASSETS)/Example.json)
	/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier local.agentcorner.plush.preview" "$(PREVIEW)/Contents/Info.plist"

.PHONY: preview-check demo-five demo-quiet
preview-check: preview-app
	@set -eu; directory=$$(mktemp -d); trap 'rm -rf "$$directory"' EXIT; \
	cp -R "$(PREVIEW)" "$$directory/Preview.app"; \
	cd "$$directory"; ./Preview.app/Contents/MacOS/AgentCorner --verify-demo

demo-five: preview-app
	open "$(PREVIEW)" --args --demo-five

demo-quiet: preview-app
	open "$(PREVIEW)" --args --demo-quiet

preview: preview-app
	open "$(PREVIEW)"

pearl pearl-light pearl-dark meadow: preview-app
	open "$(PREVIEW)" --args --$@

.PHONY: render
render: $(BUILD)/render
	mkdir -p $(BUILD)/renders
	$<

.PHONY: smoke preview-app check
smoke: $(BUILD)/smoke
	$(call bundle,$(BUILD)/Check.app,$<)
	$(BUILD)/Check.app/Contents/MacOS/AgentCorner

.PHONY: window-check
window-check: $(BUILD)/WindowCheck
	$<

check: probe test smoke render window-check app preview-check

# The handoff is only needed for the five-session example readings.
.PHONY: pearl-preview
pearl-preview: $(BUILD)/PearlPreview
	mkdir -p Build
	$<

.PHONY: motion-preview
motion-preview: $(BUILD)/MotionPreview
	mkdir -p Build
	$<

.PHONY: source-export
source-export:
	python3 Tools/Export.py

# The generated icon ships with the sources. Rebuild it only when the art changes.
.PHONY: cloud-icon
cloud-icon: $(BUILD)/CloudIcon
	mkdir -p $(BUILD)/AgentCorner.iconset Build/Brand
	$<
	iconutil --convert icns $(BUILD)/AgentCorner.iconset --output App/AgentCorner.icns
