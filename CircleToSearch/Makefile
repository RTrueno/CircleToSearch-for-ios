TARGET := iphone:clang:latest:16.0
ARCHS := arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = CircleToSearch

CircleToSearch_FILES = src/Tweak.xm src/CTSLensUploader.m src/CTSOverlayWindow.m
CircleToSearch_CFLAGS = -fobjc-arc -Wall -Wextra -Wno-unused-parameter
CircleToSearch_FRAMEWORKS = UIKit CoreGraphics QuartzCore CoreImage Vision

include $(THEOS_MAKE_PATH)/tweak.mk
