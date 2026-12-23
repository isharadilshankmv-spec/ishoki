# Ishoki

Ishoki is a personal fork of [Poki](https://github.com/JosssphZhou/poki), the open-source iPhone agent app by Joseph Zhou. It is based on Poki. It is not Poki, and the Poki project neither makes nor endorses it.

## What differs from Poki

- The name, the app icon and the character. Poki's bear and its other brand assets are not used in the iPhone app ([BRAND.md](BRAND.md)); the pictures are drawn by `native/ios-app/scripts/make-ishoki-art.swift`.
- A black, white and grey look in the system font.
- Web Control: the iPhone can take tasks from its owner's own relay page (`native/ios-app/Poki/WebControl`).
- Unlock for Agents, a switch that is off until the owner turns it on: the agents they allowed can then unlock the iPhone for a task, by the passcode the owner saved on the phone, and the phone is locked again when the task ends. The passcode never leaves the iPhone.
- No update offers from the Poki project.

## What is the same

The code is Poki's, with these changes, under the same AGPL-3.0-only license ([LICENSE](LICENSE)). Copyright and license notices are kept, and so are [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [BRAND.md](BRAND.md).

File names, bundle identifiers (`nz.zheha.poki`) and the `poki://` link scheme still carry Poki's name, because the app's saved data and signing depend on them. The string catalogues keep Poki's keys, which the Swift code looks texts up by, and hold a second entry under the new name for the messages the launcher and the engine make at run time (`native/ios-app/scripts/add-renamed-catalog-keys.py`). Builds of this fork are made for its owner's own devices and are not given to anyone else.

The parts of the repository this fork does not build or change are as they are in Poki, under Poki's terms: the Mac setup app (`desktop/`), the runner (`native/ios-runner/`) and the documents under `docs/`.

Poki's own release, promotion and contributor workflows are not in this fork, so nothing here publishes to Poki's channels or asks its maintainers for anything. The iPhone app is built by `.github/workflows/web-control-ipa-xcode26.yml`, and checked on the iOS Simulator by `.github/workflows/ishoki-check.yml` (the engine's tests, the automation code, a picture of every screen, the agent loop with a scripted model, and the app's unit tests). Both are started by hand.

For what the app does and how to set it up, see the [Poki repository](https://github.com/JosssphZhou/poki).
