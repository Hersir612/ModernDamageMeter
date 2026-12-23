-- SPDX-License-Identifier: GPL-3.0-or-later
-- English locale — the source catalog. ASCII only, so it ships UTF-8 in every release zip.
-- Keep keys in sync with rus.lua. Reference from code as L.KEY (see Scripts/Locales.lua).
Locales.eng = {
	-- display modes (the meter header + the switch menu)
	MODE_DAMAGE      = "Damage Done",
	MODE_DPS         = "DPS",
	MODE_DMG_TAKEN   = "Damage Taken",
	MODE_FF          = "Friendly Fire",
	MODE_HEAL        = "Healing Done",
	MODE_HPS         = "HPS",
	MODE_OVERHEAL    = "Overhealing",
	MODE_HEAL_TAKEN  = "Healing Taken",
	MODE_ABSORB      = "Shields Absorbed",
	MODE_DEATHS      = "Deaths",
	-- short mode labels
	SHORT_DONE       = "Done",
	SHORT_DPS        = "DPS",
	SHORT_TAKEN      = "Taken",
	SHORT_FF         = "FF",
	SHORT_HPS        = "HPS",
	SHORT_OVER       = "Over",
	SHORT_ABSORB     = "Shields",
	SHORT_DEATHS     = "Deaths",

	-- breakdown tabs
	TAB_SPELLS       = "Spells",
	TAB_TARGETS      = "Targets",
	TAB_DEATH        = "Death",
	TAB_GRAPH        = "Graph",
	TAB_BUFFS        = "Buffs",

	-- hover tooltip (the Details! cooltip) column headers
	TIP_SPELLS       = "Spells",
	TIP_PETS         = "Pets",
	TIP_AGGRESSORS   = "From",                    -- damage taken: who hit
	TIP_HEALERS      = "Healers",
	TIP_PCT          = "%",
	TIP_HPS          = "HPS",
	TIP_TITLE_N      = "%s (%d)",                 -- a block that does not show all its rows: title, how many there are
	TIP_AMOUNT       = "Amount",
	TIP_DPS          = "DPS",
	TIP_TARGETS      = "Targets",

	-- window chrome buttons
	BTN_LOCK         = "Lock",
	BTN_UNLOCK       = "Unlock",
	-- the header buttons: the full word, and one letter for a window too narrow for the words
	HB_MODE          = "Mode",
	HB_SEG           = "Fight",
	HB_REPORT        = "Report",
	HB_RESET         = "Reset",
	HB_CLOSE         = "X",
	HB_MODE_SHORT    = "M",
	HB_SEG_SHORT     = "F",
	HB_REPORT_SHORT  = "R",
	HB_RESET_SHORT   = "0",
	HB_OPTIONS_SHORT = "O",
	BTN_SIZE         = "Size",
	BTN_CLOSE        = "Close",
	HINT_DEATH_PREV  = "Previous death",
	HINT_DEATH_NEXT  = "Next death",
	HINT_SWAP        = "Swap the fights",

	-- breakdown headers + recap labels
	HDR_BUFF_UPTIME  = "Buff uptime",
	HDR_DAMAGE_GRAPH = "Damage graph",
	HDR_HEALING_GRAPH = "Healing graph",
	GRAPH_NO_DATA    = "no data",
	GRAPH_GROUP      = "Group",
	GRAPH_FIGHT_SUMMARY = "Fight summary",
	GRAPH_PLAYER     = "Player",
	GRAPH_RAGE       = "Determination",
	GRAPH_RANGE      = "%s s",
	GRAPH_PEAK_AVG   = "peak %s/s  avg %s/s",   -- %s peak, %s avg
	DEATH_NONE       = "no deaths recorded",
	BUFF_NONE        = "no buffs recorded",
	BUFF_EXCLUSIONS  = "Exclusions",
	BUFF_EXCLUSIONS_EMPTY = "No hidden effects",
	BUFF_RESTORE     = "Restore",
	BUFF_HIDE        = "Hide effect",
	BUFF_TRACK       = "Track hit coverage",
	BUFF_UNTRACK     = "Stop tracking hit coverage",
	BUFF_HIT_COVERAGE = "%.1f%% of hits",
	BUFF_HEAL_COVERAGE = "%.1f%% of heals",
	BUFF_TARGET      = "Target debuffs",
	TARGET_NONE      = "no targets recorded",
	DEATH_TAG        = "Death",
	KILLING_BLOW     = "*killing blow*",
	BY_TARGET        = "by target",
	-- spell statistics (the spell drill-down, above its targets)
	ST_NORMAL        = "Normal",
	ST_CRIT          = "Critical",
	ST_GLANCING      = "Glancing",
	ST_HITS_MINMAX   = "%s: %d  min %s / avg %s / max %s",
	ST_HITS          = "%s: %d",
	ST_HITS_AVG      = "%s: %d  avg %s",
	ST_MISSES        = "Misses: %d, dodges: %d",
	ST_REDUCED       = "Reduced: %d hits  min %s / avg %s / max %s",
	ST_KIND_BLOCK    = "block %s",
	ST_KIND_PARRY    = "parry %s",
	ST_KIND_RESIST   = "resist %s",
	ST_KIND_BARRIER  = "barrier %s",
	ST_KIND_ABSORB   = "absorb %s",
	ST_KIND_MULT     = "multipliers %s",
	ST_OVERHEAL      = "Overhealing",
	ST_WOUNDS        = "Wound difficulty",
	-- death recap
	DEATH_N_OF       = "Death %d/%d  (%02d:%02d)",   -- index, count, mm, ss
	DEATH_CRIT       = "(crit)",
	DEATH_MISS       = "miss",
	DEATH_BUFFS      = "Wearing at death:",
	DEATH_BUFFS_MORE = "and %d more",
	-- death announcements (%1 = who, %2 = ability, %3 = amount, %4 = source)
	DEATH_ANNOUNCE   = "%s dies to \"%s\" %s (%s)",
	DEATH_ANNOUNCE_NOSRC = "%s dies",
	-- the death watch (deaths counted across the evening, fights or not)
	WATCH_STARTED    = "death watch started",
	WATCH_STOPPED    = "death watch stopped",
	WATCH_RESET      = "death watch reset",
	WATCH_HEADER     = "Death watch since %s, %d total:",
	WATCH_HEADER_OFF = "Death watch (stopped, since %s), %d total:",
	WATCH_NONE       = "no death watch kept",
	WATCH_ROW        = "%d. %s - %d",
	MENU_WATCH_START = "Death watch: start",
	MENU_WATCH_STOP  = "Death watch: stop",
	MENU_WATCH_SHOW  = "Death watch: show",
	-- the fights window (boss journal + fight comparison)
	MENU_BOSSES      = "Boss journal",
	MENU_COMPARE     = "Compare fights",
	FIGHTS_TAB_BOSSES = "Bosses",
	FIGHTS_TAB_COMPARE = "Compare",
	FIGHTS_TAB_DEATHS = "Deaths",
	FIGHTS_DEATHS_MENU = "Death journal",
	FIGHTS_DEATHS_HDR = "Deaths in fight (%d)",
	FIGHTS_BOSSES_HDR = "Boss journal: %d",
	FIGHTS_BOSS_HDR  = "%s | %s | raid %s/s",     -- target, mm:ss, raid DPS
	FIGHTS_PER_SEC   = "/s",
	FIGHTS_NO_BOSSES = "no boss fights yet",
	FIGHTS_NEED_TWO  = "needs at least two fights",
	FIGHTS_RAID      = "Raid",
	FIGHTS_NEW       = "new",
	FIGHTS_COMPARE_HDR = "Compare: %s (A > B)",
	SEG_NAMED        = "%s: %s",                  -- segment label, main target

	-- switch / context menu sections + items
	MENU_DAMAGE      = "Damage",
	MENU_HEALING     = "Healing",
	MENU_MISC        = "Misc",
	MENU_TOOLS       = "Tools",
	-- the breakdown's own buttons
	BD_PLAYER        = "Player",
	BD_SEGMENT       = "Fight",
	BD_REPORT        = "Report",
	BD_NO_DATA       = "%s is not in that fight",   -- %s = the player
	BD_PET_CLOSED    = "+ %s (%d)",               -- a pet's row in the spell list: name, how many spells; click opens
	BD_PET_OPEN      = "- %s (%d)",
	SEG_BOSS_MARK    = "* ",                     -- before a boss fight in the segment menu
	-- the lines beside a fight in the segment menu
	PREV_ENEMY       = "Enemy: %s",
	PREV_TIME        = "Time: %s",
	PREV_DAMAGE      = "Damage: %s",
	PREV_RAID_DPS    = "Raid DPS: %s",
	PREV_HEALING     = "Healing: %s",
	PREV_END         = "Ended: %s",
	PREV_MERGED_N    = "Fights: %d",
	PREV_LAST_FIGHTS = "Last fights:",
	RESET_OVERALL    = "Reset the overall",
	RESET_FIGHTS     = "Remove fights, keep the overall",
	RESET_ALL        = "Reset everything",
	RESET_ALL_CONFIRM = "Click again: reset everything",
	MENU_REPORT_TOP  = "Report top %d",          -- %d = report size
	REPORT_SELF      = "To my chat",             -- a report channel: the player's own chat

	-- segments
	SEG_CURRENT      = "Current",
	SEG_OVERALL      = "Overall",
	GRID_SEGMENTS    = "Fights >>",              -- the switch grid: to the list of fights
	GRID_MODES       = "<< Modes",               -- ...and back
	SEG_FIGHT_N      = "Fight -%d",              -- %d = segments back
	RESET_TAG        = "reset",                  -- the transient header after Reset data

	-- options window
	OPT_TITLE        = "Options",
	OPT_RANK         = "Rank numbers",
	OPT_REPORTN      = "Report top-N",
	OPT_HISTMAX      = "History fights",
	OPT_PERSISTN     = "Persisted fights",
	OPT_RECAPSEC     = "Death recap, sec",
	OPT_DEATHCHAT    = "Deaths to chat",
	OPT_DEATHSCREEN  = "Deaths on screen",
	OPT_TIPFULL      = "Full tooltip",
	OPT_MENUHOVER    = "Menus on hover",
	OPT_SHOWME       = "Always show me",
	OPT_VALOR        = "Valor: split damage",
	OPT_TIERED       = "Tiered redraw",
	OPT_OUTLINE      = "Outline",
	OPT_OUTLINE_NONE = "None",
	OPT_OUTLINE_THIN = "Thin",
	OPT_OUTLINE_THICK = "Thick",

	-- the Valor split (the support buff, as the client names it — the English name is a guess
	-- until an English client is seen; the tooltip block)
	BUFF_VALOR       = "Valor",
	TIP_VALOR        = "Valor",
	TIP_VALOR_OWN    = "Own damage",
	TIP_VALOR_FROM   = "From %s",                   -- %s = the support whose Valor it was
	TIP_VALOR_TO     = "Gave %s",                   -- %s = the member it was given to

	-- chat messages
	CHAT_LOADED      = "loaded. /mdm dps | hps | overall | current",
	CHAT_RESET       = "data reset",
	MENU_MORE_N      = "... %d more",                -- a menu that does not fit: how many entries are not shown
	CHAT_REPORT_NONE = "report: no data",
	CHAT_RESET_OVERALL = "overall reset",
	CHAT_RESET_FIGHTS = "fights removed, the overall is kept",
	CHAT_RESET_USAGE = "reset: /mdm reset all | overall | fights",
	CHAT_HIDDEN_HINT = "the meter is closed. Click the mdm button to reopen it.",
	CHAT_ME_NONE     = "me: you are not in this view",
	CHAT_USAGE       = "damage|dps|dtaken|ff|shields|heal|hps|overheal|htaken|deaths · current|prev|next|overall · report [n] · show|hide|toggle · me · options",
}
