TARGET := iphone:clang:latest:16.0
ARCHS = arm64
THEOS_PACKAGE_SCHEME = rootless
include $(THEOS)/makefiles/common.mk
TWEAK_NAME = MusicHaptics16
MusicHaptics16_FILES = Tweak.x
MusicHaptics16_CFLAGS = -fobjc-arc
MusicHaptics16_FRAMEWORKS = Foundation AudioToolbox CoreHaptics
include $(THEOS_MAKE_PATH)/tweak.mk
