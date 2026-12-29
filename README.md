# RatCatcher Notes

<img src="images/ratcatchernotes-curseforge.png" alt="RatCatcher Notes" width="200">

A World of Warcraft addon for notes and positive, neutral or negative ratings on players. Notes are shared with your guild and appear when you hover over a player.

## Features

- **Notes per author.** Every note belongs to the character who wrote it, so several guild members can each have their own note on the same player. You can only edit or delete your own.
- **Positive, neutral or negative rating.** Mark a player as Positive (green check), Neutral or Negative (red cross), with or without a written note. Neutral is the default.
- **See it on hover.** A player's tooltip shows how many notes they have, the count of positive and negative ratings, and the latest notes with their authors.
- **Guild sync.** Notes and ratings are shared automatically with guild members who have the addon. When you log in, you get everything that changed while you were away. Deletions are shared too.
- **Looking for Group.** Listings in the group browser get a check or cross when the leader or a member has ratings, and hovering a listing shows their notes beside the tooltip.
- **Right-click menu.** Right-click a player on unit frames, in chat or in the guild roster and choose "RatCatcher note".
- **Search.** Browse every player with notes and filter by name.
- **Level, race, class and guild.** Shown for the selected player, and names in the list get their class color. Click a player to look them up: first nearby players, your group and your guild roster, then `/who`. What is not known yet shows as "-". `/who` only finds players who are online, and the server allows one search every few seconds. "Last synced" shows when the details were last updated. These details are looked up by each client and are not part of the guild sync.
- **Ignore = negative rating.** When you put someone on your ignore list, they get a negative rating from you and your note on them starts with "Ignored on <date>." Any note you already had is kept below that line. People who were on your ignore list before you installed the addon are left alone.
- **Minimap button.** Click it to open the notes window, drag it to move it around the minimap.

## Installation

Copy the `RatCatcherNotes` folder into `World of Warcraft\_<version>_\Interface\AddOns\`, then restart the game or type `/reload`.

## Usage

| Command | What it does |
| --- | --- |
| `/rcn` | Open or close the notes window (also the minimap button and the addon compartment) |
| `/rcn minimap` | Hide or show the minimap button |
| `/rcn target` | Open the note for your current target |
| `/rcn Alex Andersson` | Open the note for that player (on other clients: `/rcn Name` or `/rcn Name-Realm`) |

To start a note on someone new, type their name in the search box and press Enter.

## Good to know

- On WoW Forever, characters have a first name and a surname, and a note belongs to the whole name ("Alex Andersson"). Two characters called Alex are kept apart. When you type a name, write both parts. On other clients a note belongs to "Name-Realm".
- Each character is its own entry, both as the player you rate and as the author. Alts are not linked.
- Notes can be up to 1000 characters.
- Notes are only shared with guild members who also have RatCatcher Notes installed.
- A synced note shows who wrote it, but the addon cannot prove that person sent it. Sync is meant for a guild that trusts its members.

## How sync works

Messages go over the `GUILD` addon channel with the prefix `RatCatchNotes`.

- `D^id^i^n^payload`: part `i` of `n` of a note record. A record is `target^author^time^rating^text`, with `~` and line breaks escaped in the text.
- `Q^since`: asks the guild for everything that changed after `since` (server time).

When several players can answer a request, the first one sends and the others wait and only send what is still missing. If two versions of the same note conflict, the newest one wins. A deleted note is kept for 90 days so the deletion reaches everyone.

Data is saved in the `RatCatcherNotesDB` saved variable.
