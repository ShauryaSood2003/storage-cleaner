# Storage Cleaner

A small Mac app that shows what is filling up your storage and lets you clear it safely.

- **Everyday:** browser, Spotify, Slack and Teams caches, the Trash, old installers, large files, iPhone backups, and apps you no longer open.
- **Developer:** npm, Bun, uv, Gradle, Xcode, Swift and Homebrew caches, Docker images, simulators and test browsers.

| Everyday | Developer |
|---|---|
| ![The Everyday tab, listing caches, the Trash, old installers and large files](docs/everyday.png) | ![The Developer tab, listing package caches, simulators and Docker images](docs/developer.png) |

<sub>Shown with sample data.</sub>

## Set it up

You need macOS 14 or later.

1. Install Apple's free command line tools. Skip this if you already have them or Xcode.

   ```
   xcode-select --install
   ```

2. Download and build the app.

   ```
   git clone https://github.com/ShauryaSood2003/storage-cleaner.git
   cd storage-cleaner
   ./build.sh
   ```

3. Open **Storage Cleaner** with Spotlight (Cmd+Space). It is installed in the `Applications` folder inside your home folder.

The app is built on your own Mac, so macOS opens it without a warning about an unknown developer.

## Permissions

The app works without any extra permission. To also see the Trash, iPhone backups, Photos, Messages, Mail and the Safari, Slack and Teams caches, turn on Storage Cleaner in **System Settings > Privacy & Security > Full Disk Access**.

**Find Large Files** looks in Downloads, Desktop, Documents, Movies, Music and Pictures. macOS may ask you to allow this.

## What it does with your files

- Nothing is deleted until you confirm.
- Caches are deleted for good. They come back by themselves when needed.
- Personal files and backups only go to the Trash, and only the ones you tick.
- Emptying the Trash and erasing a simulator can't be undone. The app says so first.
- Photos, Messages, Mail and Docker volumes are only shown, never deleted.
- A cache is not cleared while the app that uses it is open.
- Nothing is sent anywhere. The app makes no network requests.

## Update or remove

To update, quit the app, then run `git pull` and `./build.sh`. macOS treats the new build as a different app, so if you gave it Full Disk Access, remove it from that list and add it again.

To remove it, quit the app and drag it from the `Applications` folder in your home folder to the Trash.

## Tests

`swift test` needs Xcode. The tests only use temporary folders.

## License

Free for anyone to use, change and share under the [MIT License](LICENSE).
