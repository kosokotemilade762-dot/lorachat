# LoRaChat

Off-grid, BitChat-inspired messenger. A Flutter phone app talks over BLE to an
ESP32-C3 + E220 LoRa node, and the nodes relay messages to each other in a mesh.

- Plan: [docs/PLAN.md](docs/PLAN.md)
- Working notes, build and flash: [CLAUDE.md](CLAUDE.md)
- Hardware bring-up: [docs/PHASE0.md](docs/PHASE0.md)

Builds run in GitHub Actions. Download the firmware `.bin` and the APK from a workflow run's
**Artifacts** section.
