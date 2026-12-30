#!/bin/bash
# test-ready-units-gate.sh - the Stop hook hooks/ready_units_gate.py: a turn that closes while a unit of an in-progress
# plan can be started is stopped once, naming the units; every case where it stays silent passes.
# The throwaway agent, conversation records and Stop payloads are made in helpers/ready_units_cases.py. One FAIL line per
# case off, then the count and the time of one hook call in ms.
set -u
exec python3 "$(cd "$(dirname "$0")" && pwd)/helpers/ready_units_cases.py"
