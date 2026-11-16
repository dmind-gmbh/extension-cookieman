#!/bin/bash

# Same audits as the CI. A finding must not stop "ddev start". The output of a hook is no terminal, so the colours
# must be forced.
FORCE_COLOR=1 composer ci:audit || true
