.PHONY: build test

XCODEBUILD = xcodebuild -project Graph.xcodeproj -scheme Graph \
	-derivedDataPath build/local -onlyUsePackageVersionsFromResolvedFile \
	CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= CODE_SIGN_IDENTITY=-

build:
	$(XCODEBUILD) build -configuration Release -destination 'generic/platform=macOS' \
		ENABLE_HARDENED_RUNTIME=NO
	codesign --verify --deep --strict build/local/Build/Products/Release/Graph.app

test:
	$(XCODEBUILD) test -configuration Debug -destination "platform=macOS,arch=$(shell uname -m)"
