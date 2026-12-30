CFLAGS ?= -O2 -g
CFLAGS += -std=gnu11 -Wall -Wextra -Wshadow
SRC = modem-proto.c modem-files.c
HDR = modem-proto.h modem-files.h
CHECK = -fsanitize=address,undefined -fno-sanitize-recover=all

lagos-modem-files: lagos-modem-files.c $(SRC) $(HDR)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $< $(SRC)

test-modem-files: test-modem-files.c $(SRC) $(HDR)
	$(CC) $(CFLAGS) $(CHECK) -o $@ $< $(SRC)

lagos-modem-at: lagos-modem-at.c modem-at.c modem-at.h modem-link.c modem-link.h
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $< modem-at.c modem-link.c

test-modem-at: test-modem-at.c modem-at.c modem-at.h
	$(CC) $(CFLAGS) $(CHECK) -pthread -o $@ $< modem-at.c -lutil

test-modem-link: test-modem-link.c modem-link.c modem-link.h
	$(CC) $(CFLAGS) $(CHECK) -o $@ $< modem-link.c

lagos-modem-sms: lagos-modem-sms.c modem-sms.c modem-sms.h modem-at.c modem-at.h
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $< modem-sms.c modem-at.c

test-modem-sms: test-modem-sms.c modem-sms.c modem-sms.h modem-at.c modem-at.h
	$(CC) $(CFLAGS) $(CHECK) -pthread -o $@ $< modem-sms.c modem-at.c -lutil

test: test-modem-files test-modem-at test-modem-link test-modem-sms lagos-modem-files
	./test-modem-files
	./test-modem-at
	./test-modem-link
	./test-modem-sms
	./test-modem-copy.sh
	./test-modem-service.py

clean:
	rm -f lagos-modem-files lagos-modem-at lagos-modem-sms test-modem-files test-modem-at \
		test-modem-link test-modem-sms

.PHONY: test clean
