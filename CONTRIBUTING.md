# Contributing to Tact

Open an issue to discuss a change to gesture behavior or private macOS APIs before starting a larger pull request. For a bug, include the macOS version, trackpad or monitor model, and steps to reproduce.

Run `./scripts/test.sh` and `./scripts/build.sh` from the repository root. Add synthetic touch-frame tests for changes to the gesture engine. For changes involving the event tap, use physical hardware to check normal pointer movement, dragging, and two-finger scrolling.

Keep the app responsive when idle. Inspect private APIs on the macOS versions you test and handle missing symbols without crashing. Keep build products, signing preferences, and credentials out of commits.
