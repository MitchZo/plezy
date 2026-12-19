# Plezy channel hub

A small server that runs next to Plex and keeps one shared set of virtual channels for every TV in the house:

- **Channels.** A channel made or edited on any TV shows up on all of them within a second or two.
- **Schedules.** Every TV airs the same thing on the same channel at the same time.
- **Lineups.** The list of what a channel can play is worked out once and shared, so the other TVs skip that step.

Without a hub, Plezy works as before: channels stay on the TV they were made on.

## Run it

On the Plex machine, with Docker installed:

```sh
git clone https://github.com/MitchZo/plezy.git
cd plezy/hub
docker compose up -d --build
curl http://localhost:32700/health
```

The last line should print `{"app":"plezy-hub",...}`. Data is kept in `plezy/hub/data`. If the machine runs a firewall, open port 32700 (for ufw: `sudo ufw allow 32700/tcp`).

To update: `git pull && docker compose up -d --build` in the same folder.

## Connect the TVs

Nothing to set. Plezy looks for the hub on port 32700 (Plex itself uses 32600) of the machine your media server is on, and **Live TV → Channels → Channel hub** shows "Shared · <address>" once it is found. If the hub runs somewhere else, choose **Enter its address** there.

The first TV to find the hub gives it the channels it already has. Every TV then shows the hub's channels. If the hub stops answering, each TV keeps playing from its last copy and catches up when the hub is back. Edits made in the meantime are sent then, unless another TV changed the channels first.

## Backups

Every day the channels change, the hub saves a copy of them in `plezy/hub/data/backups`, named by date (`channels-2026-12-16.ztv.json`). The last 30 are kept. Each is a channel file, the same kind the TV's **Share channels** page saves.

To restore one:

1. On a phone or computer on the same network, open `http://<hub machine>:32700/backups` and download the backup you want.
2. On the TV, open **Channel settings → Share channels** and scan the code with your phone.
3. On that page, choose **Choose a channel file** and pick the backup. The TV shows its channels; choose which to add.

The backups sit on the same machine as the hub, so copy that folder somewhere else too (another drive, or a synced folder). To change where they go or how many are kept, set `BACKUP_DIR` (a path inside the container) or `BACKUP_KEEP` under `environment:` in `docker-compose.yml`. With `PLEZY_HUB_TOKEN` set, the backups page needs the token too, so a browser can't open it; copy the files from the folder instead.

## Channel bugs

A bug is the small logo a channel shows in a corner of the picture. Put SVG or PNG files in `plezy/hub/data/bugs` (the folder is made when the hub starts). On a TV, open a channel's settings and choose **Bug** to pick one; new files show up there without restarting anything.

What works best:

- **SVG**, so it stays sharp. PNGs should be at least 256 pixels on their short side.
- **A transparent background**, cropped tight to the logo. Anything else shows as a box in the corner.
- **One simple shape** if you want it shown the way real channels do, white and see-through: the TV turns every visible part of the logo white, so a logo drawn on a solid background becomes a white box. Logos with colours that matter can be shown as they are instead.
- **File names** of letters, numbers, spaces and `. _ - ( ) & +` only, ending in `.svg` or `.png`.

To keep them somewhere else, set `BUGS_DIR` (a path inside the container) under `environment:` in `docker-compose.yml`.

## Tune the Plex server for several TVs

These are Plex settings, not hub settings. They help when several TVs watch at once.

**Hardware transcoding (Intel Quick Sync, needs Plex Pass).** Transcodes run on the chip's video engine instead of the CPU, so many streams can run at once.

1. Check the chip is visible: `ls /dev/dri` should list `renderD128`.
2. Plex installed directly on Linux: run `sudo usermod -aG render,video plex`. On Debian or Ubuntu, also run `sudo apt install intel-media-va-driver-non-free`. Then restart Plex: `sudo systemctl restart plexmediaserver`.
3. Plex running in Docker: add `devices: ["/dev/dri:/dev/dri"]` to its compose service.
4. In Plex: **Settings → Transcoder →** turn on **Use hardware acceleration when available** and **Use hardware-accelerated video encoding**.

**Transcode in memory.** Temporary transcode files go to RAM instead of the disk, so they are faster to write and save wear. This needs a few GB of free memory.

- Plex installed directly on Linux: set **Settings → Transcoder → Transcoder temporary directory** to `/dev/shm`.
- Plex running in Docker: add `tmpfs: ["/transcode:size=4g"]` to its compose service, then set that directory to `/transcode`.
