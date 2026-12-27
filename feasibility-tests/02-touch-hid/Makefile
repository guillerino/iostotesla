TARGET := iphone:clang:latest:15.0
ARCHS = arm64
THEOS_PACKAGE_SCHEME = roothide

include $(THEOS)/makefiles/common.mk

TOOL_NAME = hid_test
hid_test_FILES = hid_test.m
hid_test_CFLAGS = -fobjc-arc -Wall -O2
hid_test_FRAMEWORKS = Foundation CoreGraphics IOKit
hid_test_CODESIGN_FLAGS = -Sentitlements.plist

include $(THEOS_MAKE_PATH)/tool.mk
