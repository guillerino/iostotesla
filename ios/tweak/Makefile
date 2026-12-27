TARGET := iphone:clang:latest:15.0
ARCHS = arm64
THEOS_PACKAGE_SCHEME = roothide

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = TeslaCastHelper
TeslaCastHelper_FILES = Tweak.x
TeslaCastHelper_CFLAGS = -fobjc-arc -Wall -O2
TeslaCastHelper_FRAMEWORKS = Foundation

include $(THEOS_MAKE_PATH)/tweak.mk
