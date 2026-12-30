CFLAGS ?= -O2 -g
CFLAGS += -std=gnu11 -Wall -Wextra -Wshadow
SRC = modem-proto.c modem-files.c
HDR = modem-proto.h modem-files.h
CHECK = -fsanitize=address,undefined -fno-sanitize-recover=all

lagos-modem-files: lagos-modem-files.c $(SRC) $(HDR)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $< $(SRC)

test-modem-files: test-modem-files.c $(SRC) $(HDR)
	$(CC) $(CFLAGS) $(CHECK) -o $@ $< $(SRC)

test: test-modem-files
	./test-modem-files

clean:
	rm -f lagos-modem-files test-modem-files

.PHONY: test clean
