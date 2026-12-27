TARGET := iphone:clang:latest:15.0
ARCHS = arm64
THEOS_PACKAGE_SCHEME = roothide

include $(THEOS)/makefiles/common.mk

TOOL_NAME = capture_test
capture_test_FILES = capture_test.m
capture_test_CFLAGS = -fobjc-arc -Wall -O2
capture_test_FRAMEWORKS = Foundation CoreGraphics IOSurface QuartzCore
capture_test_CODESIGN_FLAGS = -Sentitlements.plist

include $(THEOS_MAKE_PATH)/tool.mk
