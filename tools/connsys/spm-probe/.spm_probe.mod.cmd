savedcmd_spm_probe.mod := printf '%s\n'   spm_probe.o | awk '!x[$$0]++ { print("./"$$0) }' > spm_probe.mod
