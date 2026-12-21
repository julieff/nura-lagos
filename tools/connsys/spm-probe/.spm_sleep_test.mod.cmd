savedcmd_spm_sleep_test.mod := printf '%s\n'   spm_sleep_test.o | awk '!x[$$0]++ { print("./"$$0) }' > spm_sleep_test.mod
