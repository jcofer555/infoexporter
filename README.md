# InfoExporter

An Ashita v4 addon for HorizonXI. It keeps a record of every character you log in on and shows it in one **Character Info** window. It also adds a small gil and items panel and an EXP bar at the bottom of the screen.

## Install

1. Copy this whole repo into `addons\infoexporter\`, so you have `addons\infoexporter\infoexporter.lua`, `slips.lua`, `exp_camps.lua`, `aggro_mobs.lua`, `log_guides.lua`, `atlist.lua` and the `metrics\` folder side by side.
2. Optional: put `log_names.lua` next to it, or in `config\addons\infoexporter\`. It holds the quest and mission names shown on the Quests and Missions tabs.
3. In game, type `/addon load infoexporter`.

## The Character Info window

The window starts hidden, with only a small **Show** button on screen. Click **Show** or type `/info` to open it.

Use the **Character** box at the top to pick which saved character to look at. Total gil across all your characters is shown next to it. In the Jobs, Combat, Magic, Crafting and Warps tabs you can click a column header to sort by it (click again to reverse). Under that, on every tab, are the Theme dropdown, the Aggro warning tint checkbox, and your job, level, EXP, TNL and EXP boost.

| Tab | What it shows |
|---|---|
| Status | Stats and resistances, plus details from `/checkparam` |
| Jobs | The level of every job, in alphabetical order |
| Combat / Magic / Crafting | Skill levels in alphabetical order, with the job they were captured on. Crafting also lists HorizonXI's Clamming skill, read from your clamming skill-up messages |
| Rank | Nation rank and fame |
| Currencies | Every currency that isn't 0, with gil listed last |
| Resets | Countdowns for Test Your Mite, Pulling the Strings, Pulling the Plug, Eco Warrior (with the nation rotation) and Highwind |
| Warps | Gate crystals (Teleport spells) and outpost warps |
| Key Items | Temporary and permanent key items, with a search box |
| Quests / Missions | Your quest and mission log by area, with a search box |
| Items | Searches the bags of every saved character, like the Find addon (storage slips included), with job, equipment slot and item level filters |
| Gil History | Every gil change with date, time, amount, balance and where it came from or went (see below) |
| Exp History | Every EXP and limit point gain with date, time, chain number, the monster it came from and your job (see below) |
| Abilities | Look up job abilities, spells, songs, ninjutsu, traits, blood pacts, pet commands and weapon skills: which jobs get them, at what level, and details (see below) |
| Exp Camps | EXP camps from the HorizonXI wiki (party, mana burn, undead/cure burn, BST burn and BST solo), with camp type, section and zone pickers, search, a level range box (like `30-35`), and an "only my level" filter |
| LFP | Builds a looking-for-party message from your jobs and sends it to the channels you pick (see below) |
| Settings | Turn tabs and background checks on or off (see below) |
| Metrics | A full copy of the Metrics parser (see below) |

The current character's data refreshes every 60 seconds while the window is open.

### Show and Hide

- **Hide button (top right of the window):** hides the whole window and leaves a small **Show** button in its place.
- **The X on the window:** hides it the same way as the Hide button.
- **The separate button:** reads **Show** while the window is hidden and **Hide** while it's open, so you can toggle the window from either spot.
- **Shift + drag the separate button** to move it anywhere. Its spot is saved.
- The window's own position and size are saved too.

## Gil panel

This panel is always on screen and is drawn behind other windows. It shows:

- Gil and Total gil (green at 20,000 or more, red below that)
- Silent Oil and Prism Powder (green above 7, orange from 3 to 7, red at 2 or fewer)
- Shihei and Shinobi-Tabi (green above 20, orange from 6 to 20, red at 5 or fewer)
- Instant Warp and Instant Reraise
- Chariot Band (3 charges), Emperor Band (5 charges) and Empress Band (10 charges). A ring only shows if you own it, and each one has its own recast countdown.
- Warp Cudgel, Reraise Earring and Reraise Hairpin uses (added up across every copy you own)
- Food rows for your current main job, always at the bottom:
  - **BST:** Tuna Sushi, with the Silent Oil colors.
  - **PLD:** Ikra Gunkan, with the Silent Oil colors.
  - **WHM and SMN:** Wizard Cookie, with the Shihei colors.
  - **NIN:** Meat Jerky and Selbina Milk, with the Silent Oil colors, and Garlic Cracker, with the Shihei colors.

**Controls:**

- **Hide / Show button on the Gil row:** switches between the full panel and a small one that shows only Gil and Total gil.
- **Shift + drag the panel** to move it. The full panel and the small panel each have their own saved spot, and clicking Hide or Show jumps the panel to that view's spot.
- **Hide button at the small panel's spot:** while the full panel is open, the small panel's button stays where it was and reads **Hide**. You can collapse the panel from there or from the full panel's own Hide. Shift + drag that button to move the small panel's spot.
- The full panel has a faint grey background so its text is easy to read. The small panel uses a lighter, see-through black.


### Gil panel items

Open the **Settings** tab and pick **Gil panel items** (or type `/info item options`, which opens it directly) to turn the gil panel on or off and choose what shows under Gil and Total gil:

- turn each item row on or off, and hide it when you have none;
- pick the main jobs it shows for (none picked = every job), and the sub jobs that can actually use it (Shihei and Shinobi-Tabi: NIN). Those sub jobs count only with **Also show rows my sub job can use** on;
- set the counts where the text changes color (low / middle / high) and the three colors;
- set the text size for the whole panel or for one row;
- add any item by its exact in-game name. Settings are saved in `tally_items.lua`.

## Bottom bar

The bottom bar shows your job, EXP, EXP/hr and TNL. While an EXP boost buff is on, it also shows how much boost you have left.

- **Drag the bar** to move it.
- **Drag its lower right corner** to resize it.

## Commands

| Command | What it does |
|---|---|
| `/info` | Shows or hides the Character Info window |
| `/find [text]` | Opens the window on the Items tab and searches for the text you typed |
| `/info gil` | Shows or hides the gil panel |
| `/info gil pos <x> <y>` | Moves whichever gil panel view is showing |
| `/info item options` | Opens Settings > Gil panel items (which rows the gil panel shows, colors, sizes) |
| `/info aggro` | Lists monsters within 25 yalms and why each one does or doesn't trigger the aggro tint |
| `/info clamming <value>` | Sets your clamming skill by hand (it is also picked up from skill-up messages) |
| `/info bar` | Shows or hides the bottom bar |
| `/info bar width <n>` / `/info bar pos <x> <y>` / `/info bar reset` | Sizes, places or resets the bottom bar |
| `/info exp <tales\|chariot\|empress\|emperor\|anniversary> <amount left>` | Sets the EXP boost tracker by hand |
| `/info exp clear` | Clears the EXP boost tracker |
| `/crystal <holla\|dem\|mea\|altep\|yhoat\|vahzl\|all>` | Marks a gate crystal as owned, or unmarks it |
| `/outpost <region>` (or `all`) | Marks an outpost warp as owned, or unmarks it. Example: `/outpost ronfaure` |
| `/testyourmite`, `/pullingthestrings`, `/pullingtheplug`, `/highwind` | Starts that event's reset timer now. Add `reset` to clear it. |
| `/ecobastok`, `/ecosandoria`, `/ecowindurst` | Records an Eco Warrior run for that nation. `/eco reset` makes the top line available again. |
| `/info chariot` (or `/info charges`) | Prints the raw data from your rings and charged items, for troubleshooting |
| `/info ki`, `/info ki dump`, `/info log`, `/info dump`, `/info find <number>` | Troubleshooting commands for key items, the quest and mission log, and currencies |

**Notes:**

- `/find` is handled by this addon. If the Find addon is also loaded, its own `/find` command won't run.
- `/checkparam` output is saved for the Status tab. Opening the window runs `/checkparam` for you, and those chat lines are hidden.

## Metrics tab

The Metrics tab runs the Metrics addon by Metra inside this window. You get its Parse, Focus, Battle Log, XP, Loot, Report and Settings tabs. Its settings window opens as its own separate window.

**Setup:**

1. Nothing to install: the Metrics code ships with InfoExporter in `addons\infoexporter\metrics\` (Metra's Metrics, BSD licensed; see `metrics\LICENSE.txt`). The separate Metrics addon isn't needed and can be deleted.
2. If the separate Metrics addon is still installed, don't load it (`/addon unload metrics`). Otherwise Metrics runs twice.
3. Set up your Metrics settings again from the Settings tab. This copy saves its settings under infoexporter's settings folder. Exports still go to `config\Metrics\`.

Metrics commands such as `/met reset` and `/met nano` still work. If the tab shows an error, copy its text so it can be fixed.

## Walkthroughs and key items

- In the **Quests** and **Missions** tabs, double-click a quest or mission to open its walkthrough: start NPC, requirements, rewards and the steps, taken from the HorizonXI wiki (`log_guides.lua`, text under CC BY-SA 4.0). Any key items the page names are listed with **[You have it]** or **[Not owned]** (rewards are marked).
- The **Status** filter in Quests / Missions has **Not started**: everything with a HorizonXI wiki page that isn't in your log yet. Search it and double-click for the walkthrough.
- The **Key Items** tab has a checkbox to also list key items you don't have that a quest or mission names. Conquest "... supplies" key items and the clamming kit count as temporary.
- There is one Walkthrough window and one Key item window; opening another quest or key item shows it in the same window. Both can be resized by dragging an edge or the bottom-right corner.
- In the **Key Items** tab, double-click a key item to see every quest and mission that names it, with Completed / Current / Not started. Click one to jump to it in the Quests or Missions tab (it's highlighted and its walkthrough opens).

## Color themes

The **Theme** dropdown above the tabs recolors the Character Info window and its
Show / Hide button. Choices: Default, Midnight, Crimson, Forest, Amethyst, Ocean, Gold, Slate and
Light. Your pick is saved in `window_settings.lua`.

## Aggro warning tint

Turn it on with the **Aggro warning tint** checkbox above the tabs (it's off by default and the setting is saved). While it's on:

- the screen gets a **light blue** tint when you're within 13 yalms of a monster that can aggro you by **sound**, and
- a **light red** tint when you're within 20 yalms of one that can aggro you by **sight** (both at once shows both).

It only counts monsters that would aggro you: aggressive ones that aren't Too Weak for your level (everything counts while you're resting). Sneak cancels the blue tint and Invisible the red one, except for true-hearing / true-sight monsters. The monster data (`aggro_mobs.lua`) is built from the HorizonXI wiki bestiary. It doesn't check which way a monster is facing or whether a wall is in the way, so treat it as a heads-up.

## LFP tab

The LFP (looking for party) tab helps you advertise for a party:

1. Tick the jobs to list. Only jobs you've unlocked are shown, with their real levels. To add jobs from your other characters, tick them under **Also include jobs from**: each one gets its own row of jobs (levels from its last `/info` save), and everything ticked goes into `{jobs}`, yours first. The message still goes out from the character you're logged in as, and saved sets remember the other characters' jobs too.
2. Pick a message from the template list, or type your own. You can manage the list too: **Add as template** adds the text in the box, **Save changes to template** overwrites the picked template with it, **Remove template** deletes the picked one, and **Reset templates** brings back the defaults. `{jobs}` becomes the jobs you ticked with their levels (for example `WAR75/NIN37`; pick a slash, space, dash, comma or spaced slash between them; the comma choice reads `NIN28 or THF16` for two jobs and `NIN28, THF16, or WAR75` for three or more with **Job separator**), and `{main}` becomes your current main job.
   **Auto-translate:** pick a category or search under the message box and click a phrase to add it as `{Phrase}` (for example `{Looking for Party}`). It's sent as the game's auto-translate phrase, the same way xmacro does it, using `atlist.lua` (every English phrase, from Windower's public resource data). Unknown `{tags}` are sent as typed.
3. Tick where to send it: Say, Party, Linkshell, Linkshell2, Shout, Yell or Tell. For Tell, type the player's name.
4. Click **Send**. Each click sends the message once to each ticked channel. When several channels are ticked, the messages go out 2 seconds apart so the game doesn't drop any. Nothing repeats or sends on a timer, so it stays within HorizonXI's rules against automation.

To keep a setup, type a name and click **Save set**. Saved sets are kept per character, and each one in the list has **Send** (sends that set's message once, to its channels), **Load** and **Delete** buttons.

## Gil History tab

Each time this character's gil goes up or down, a row is saved with the date and time, the amount (green when received, red when sent), the new balance, the source, and who it was from or to when known:

| Source | From / to |
|---|---|
| Trade | The player you traded with |
| NPC shop | The shop NPC you bought from or sold to |
| NPC trade | The NPC you traded to |
| Auction House | (none) |
| Bazaar | The buyer, or the seller you bought from |
| Delivery box | (none) |
| Monster drop | The monster you just defeated |
| Quest / NPC reward, NPC | The NPC you were talking to |
| Found / reward, Other | (none; something the addon couldn't name) |

Dropdowns filter by character (or all), direction (received or sent), source, from/to name and date (today, yesterday, last 7 or 30 days, or a month), plus a text search. Received, sent and net totals for the filtered rows show above the table, and every column header sorts. Only changes made while the addon is running are recorded, starting now. Up to 3,000 rows are kept per character.

## Exp History tab

Each EXP or limit point gain in chat ("You gain 120 experience points", including EXP chains) is saved with the date, time, amount, chain number, what it came from (the monster defeated just before, or a training regime) and your job and level at the time. EXP lost on death and level ups and downs are saved too. Dropdowns filter by character, type, source monster, job and date, plus a text search. Totals for the filtered rows show above the table, and every column header sorts. Only gains made while the addon is running are recorded, starting now. Up to 5,000 rows are kept per character.

## Abilities tab

Search for any job ability, spell, song, ninjutsu, job trait, blood pact, pet command, wyvern ability or weapon skill by name. Use the **Job** dropdown to list everything one job gets (the **My job** button picks your current main job), and the **Type** dropdown to narrow to one kind (for example SMN + Blood Pact: Rage). **Only what I have now** hides anything above your current level in that job. Each row shows the job and the level it unlocks at. Weapon skills show the skill level they need instead. Click a row to see its details below the list: every job that gets it and at what level, plus the description, MP, cast and recast times, element, skillchain and Horizon changes, where the wiki has them. The data comes from the HorizonXI wiki (CC BY-SA 4.0) and is bundled in `skills_data.lua`.

## Settings tab

The Settings tab has two pages.

**Tabs and checks**

**Window:** **Always on top** keeps the Character Info window, its Show / Hide button and the walkthrough and key item windows in front of other addon windows (XIUI and others). Other windows still come forward while you click or drag them.
XIUI (and similar overlays) draws on a layer that is always above every window, so the only way to keep it from covering the Character Info window is to hide it. With Always on top on, **Hide XIUI and other overlays while the window is open** (on by default) hides Ashita's on-screen text and overlays, which XIUI follows, while the window is showing, and brings them back as soon as you hide it.

**Tabs:** untick a tab to hide it. Hiding Items, Gil History, Exp History or Metrics also stops that tab's background work (saving bag contents, recording gil or EXP, or the damage parser).

**Background checks:** untick to stop one from running: the aggro tint, the gil panel, the bottom bar, EXP boost tracking, currency capture, conquest capture, key item capture, quest and mission log capture (this is also how the addon tells if your subjob is unlocked), fame and clamming from chat, and the controller shortcut (on an Xbox controller, press **B three times quickly** to hide the Character Info window and **X three times quickly** to show it; the presses still reach the game), and the keyboard shortcut (press **Esc three times quickly** to hide the window; Esc still reaches the game). Hover a check to see what it does. Choices are saved in `window_settings.lua`.

**Gil panel items** is the gil panel's on/off switch plus its item rows, colors and sizes (see [Gil panel items](#gil-panel-items)).

## Saved files

These files are saved in `config\addons\infoexporter\`:

| File | Holds |
|---|---|
| `char_info.lua` (and `.bak`) | All saved character data |
| `items\` | Each character's bag contents, for the Items tab |
| `conquest.lua` | Conquest region owners |
| `key_items.txt` | Key item dump output |
| `window_settings.lua` | Character Info window position and size, the Show button spot, theme, and Settings tab choices |
| `tally_settings.lua` | Gil panel spots (full and small), and whether it's collapsed |
| `bar_settings.lua` | Bottom bar position, size and visibility |
| `lfp_settings.lua` | Saved LFP tab sets, per character |
| `gil_history.lua` | Gil History tab rows, per character |
| `exp_history.lua` | Exp History tab rows, per character |
| `log_names.lua` (optional) | Quest and mission names |

Metrics settings are stored in Ashita's per-character settings folders under `config\addons\infoexporter\`.

## Requirements

- Ashita v4 (HorizonXI)
- Nothing else. InfoExporter doesn't need any other addon: the storage slip list (`slips.lua`), the EXP camp list (`exp_camps.lua`), the aggro monster list (`aggro_mobs.lua`), the quest and mission walkthroughs (`log_guides.lua`) and the Metrics code (`metrics\`) ship in its own folder. Keep the whole `addons\infoexporter\` folder together.
