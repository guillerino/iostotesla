TARGET := iphone:clang:latest:15.0
ARCHS = arm64
THEOS_PACKAGE_SCHEME = roothide

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = TeslaCastAudioTap
TeslaCastAudioTap_FILES = Tweak.x
TeslaCastAudioTap_CFLAGS = -fobjc-arc -Wall -O2
TeslaCastAudioTap_FRAMEWORKS = Foundation AudioToolbox

include $(THEOS_MAKE_PATH)/tweak.mk
