#!/bin/zsh
# Stream Tact's log messages live (Ctrl-C to stop).
/usr/bin/log stream --style compact --level debug --predicate 'subsystem == "com.haptiker.Haptiker"'
