# Local build without provisioning. Requires macOS, Xcode and the pinned submodules.
# make [iphoneos] | make maccatalyst | make SIGNING=unsigned
SIGNING ?= adhoc
SCHEME := Feather

.PHONY: all prepare iphoneos maccatalyst clean

all: iphoneos

prepare:
	bash Scripts/prepare-performance.sh

iphoneos: prepare
	xcodebuild -project Feather.xcodeproj -scheme $(SCHEME) -configuration Release \
		-destination 'generic/platform=iOS' -derivedDataPath _build/iphoneos \
		-onlyUsePackageVersionsFromResolvedFile DEPLOYMENT_LOCATION=NO CODE_SIGNING_ALLOWED=NO build
	python3 Scripts/package-local.py iphoneos "$(SIGNING)"

maccatalyst: prepare
	xcodebuild -project Feather.xcodeproj -scheme $(SCHEME) -configuration Release \
		-destination 'generic/platform=macOS,variant=Mac Catalyst' -derivedDataPath _build/maccatalyst \
		-onlyUsePackageVersionsFromResolvedFile DEPLOYMENT_LOCATION=NO CODE_SIGNING_ALLOWED=NO build
	python3 Scripts/package-local.py maccatalyst "$(SIGNING)"

clean:
	rm -rf -- _build packages
