# sim/ragepro/Makefile — standalone build for ATI 3D Rage Pro software model
#
# Builds the model library and test harness without any external dependencies.
# Not wired into the main sw/ build; used for local simulation and verification.
#
# Usage:
#   make           — build test_ragepro
#   make run       — build and run test harness
#   make clean     — remove build products

CXX      ?= g++
CXXFLAGS  = -std=c++14 -Wall -Wextra -O2 -g -I../../sw/g3cpu/platform/baremetal

SRCS = ragepro.cc ragepro_2d.cc ragepro_fb.cc ragepro_3d.cc ragepro_3d_draw.cc ragepro_3d_engine.cc
OBJS = $(SRCS:.cc=.o)
TEST_SRC = test_ragepro.cc
TEST_BIN = test_ragepro

all: $(TEST_BIN)

$(TEST_BIN): $(OBJS) $(TEST_SRC:.cc=.o)
	$(CXX) $(CXXFLAGS) -o $@ $^

%.o: %.cc ragepro.h ragepro_3d.h ragepro_3d_draw.h ragepro_3d_engine.h ../../sw/g3cpu/platform/baremetal/r3d_capture.h
	$(CXX) $(CXXFLAGS) -c -o $@ $<

run: $(TEST_BIN)
	./$(TEST_BIN)

clean:
	rm -f $(OBJS) $(TEST_SRC:.cc=.o) $(TEST_BIN)

.PHONY: all run clean
