# Install Jardascast on an iPhone, free

This uses **SideStore** and a free Apple ID. You need a computer only once (about 15 minutes). After that the iPhone renews Jardascast by itself, with no computer and no paid Apple account.

## What you need

- The iPhone, its USB cable, and Wi-Fi.
- A Windows PC or a Mac (only for the first setup).
- A free Apple ID. Safest: make a new one just for this at account.apple.com instead of her main one, so her iCloud, photos and payments are never involved.
- The file `Jardascast.ipa`.

## One-time setup

1. **On the computer:** install the free **Apple Devices** app (Windows, from the Microsoft Store) or iTunes. A Mac needs nothing extra.
2. Download **iloader** from https://iloader.app and open it.
3. Plug the iPhone in with the cable. On the iPhone, tap **Trust** and enter the passcode.
4. In iloader: sign in with the Apple ID, pick the iPhone, and choose **Install SideStore (Stable)**. Wait until it says it's done. iloader also puts the "pairing file" SideStore needs on the iPhone.
5. **On the iPhone:** Settings > General > VPN & Device Management > tap the Apple ID under Developer App > **Trust**.
6. Settings > Privacy & Security > **Developer Mode** > On. The iPhone restarts; confirm **Turn On** after it starts again.
7. Install **LocalDevVPN** from the App Store (free), open it and tap **Connect**. It only talks to the iPhone itself; it doesn't send your internet anywhere.
8. Open **SideStore** and sign in with the same Apple ID.

You can unplug the iPhone now. The computer isn't needed again.

## Install Jardascast

1. Put `Jardascast.ipa` in the iPhone's Files app (AirDrop it, or save it from iCloud Drive, email or a chat).
2. Open SideStore > **My Apps** > **+** > choose `Jardascast.ipa`.
3. Open Jardascast. When iOS asks to find devices on the local network, tap **Allow** (that's how it finds the TVs).

## Renewing (every 7 days, takes 10 seconds)

Apps installed with a free Apple ID stop opening after 7 days unless renewed. Jardascast shows a reminder on its home page 2 days before, with a **Renew** button that opens SideStore.

- In SideStore, with LocalDevVPN connected, tap the **days counter** next to Jardascast (or **Refresh All**).
- To make it automatic: Shortcuts app > Automation > **+** > Time of Day (e.g. daily 3 AM) > Run Immediately > add SideStore's **Refresh All Apps** action.

## Updating Jardascast

Install the new `Jardascast.ipa` the same way (SideStore > My Apps > +). It replaces the old one and keeps bookmarks, history and settings.

## If something goes wrong

- **SideStore says it can't reach the device / "not on Wi-Fi or VPN":** open LocalDevVPN and tap Connect, then try again. If it still fails (often after an iOS update), plug into the computer once more, open iloader and choose to place a new pairing file.
- **Jardascast won't open ("no longer available"):** it wasn't renewed in time. Open SideStore and refresh; nothing is lost.
- Free Apple IDs allow 3 sideloaded apps at once (SideStore counts as one).
