CC ?= gcc
CFLAGS ?= -O2 -Wall -Wextra
LDLIBS = -lasound -lm

alsa_test: alsa_test.c
	$(CC) $(CFLAGS) -o $@ $< $(LDLIBS)

clean:
	rm -f alsa_test

.PHONY: clean
