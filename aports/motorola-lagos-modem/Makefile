CFLAGS ?= -O2 -g
CFLAGS += -std=gnu11 -Wall -Wextra -Wshadow
SRC = modem-proto.c modem-files.c
HDR = modem-proto.h modem-files.h
CHECK = -fsanitize=address,undefined -fno-sanitize-recover=all

lagos-modem-files: lagos-modem-files.c $(SRC) $(HDR)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $< $(SRC)

test-modem-files: test-modem-files.c $(SRC) $(HDR)
	$(CC) $(CFLAGS) $(CHECK) -o $@ $< $(SRC)

lagos-modem-at: lagos-modem-at.c modem-at.c modem-at.h
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $< modem-at.c

test-modem-at: test-modem-at.c modem-at.c modem-at.h
	$(CC) $(CFLAGS) $(CHECK) -pthread -o $@ $< modem-at.c -lutil

test: test-modem-files test-modem-at
	./test-modem-files
	./test-modem-at

clean:
	rm -f lagos-modem-files lagos-modem-at test-modem-files test-modem-at

.PHONY: test clean
