CORE   := ../../MultiCast/Core
CC     ?= cc
CFLAGS ?= -std=c11 -O2 -g -Wall -Wextra -I$(CORE)
LDLIBS := -lm -lpthread

all: test sim

test_core: test_core.c $(CORE)/mc_core.c $(CORE)/mc_core.h
	$(CC) $(CFLAGS) test_core.c $(CORE)/mc_core.c -o $@ $(LDLIBS)

test_core_asan: test_core.c $(CORE)/mc_core.c $(CORE)/mc_core.h
	$(CC) $(CFLAGS) -fsanitize=address,undefined -fno-omit-frame-pointer test_core.c $(CORE)/mc_core.c -o $@ $(LDLIBS)

test_core_tsan: test_core.c $(CORE)/mc_core.c $(CORE)/mc_core.h
	$(CC) $(CFLAGS) -fsanitize=thread test_core.c $(CORE)/mc_core.c -o $@ $(LDLIBS)

sim_two_clocks: sim_two_clocks.c $(CORE)/mc_core.c $(CORE)/mc_core.h
	$(CC) $(CFLAGS) sim_two_clocks.c $(CORE)/mc_core.c -o $@ $(LDLIBS)

test: test_core
	./test_core

sanitize: test_core_asan test_core_tsan
	./test_core_asan && ./test_core_tsan

sim: sim_two_clocks
	./sim_two_clocks out

clean:
	rm -rf test_core test_core_asan test_core_tsan sim_two_clocks out

.PHONY: all test sanitize sim clean
