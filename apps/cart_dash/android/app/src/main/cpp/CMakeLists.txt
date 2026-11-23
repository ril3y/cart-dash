cmake_minimum_required(VERSION 3.18)
project(cartdash_usb C)
add_library(cartdash_usb SHARED usb_reset.c)
