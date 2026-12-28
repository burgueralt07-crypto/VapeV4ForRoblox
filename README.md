<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./README/vapelogo-white.png">
    <source media="(prefers-color-scheme: light)" srcset="./README/vapelogo-dark.png">
    <img alt="vape logo" src="./README/vapelogo.png">
  </picture>
</p>
<h2 align="center">
  A Roblox script built from the ground up for your precise needs!
  <br/>
  Rise up to the top while remaining completely untouchable.
</h2>

## Contacts
[Discord](https://discord.gg/VZEQJxMSnG)
<br/>
[Youtube](https://youtube.com/c/7GrandDadVape)

## Usage
1. Download the specific scripting utility of your choice.
2. Execute the provided loadstring below.
```luau
loadstring(game:HttpGet("https://raw.githubusercontent.com/burgueralt07-crypto/VapeV4ForRoblox/main/NewMainScript.lua", true))()
```

## Ragdoll Soccer - Silent Kick + Long Reach + Auto Steal
Loads Vape and the `Silent Kick`, `Long Reach` and `Auto Steal` modules on every Ragdoll Soccer place:
`106931373443671` (main), `76989843787467` (8v8), `134415766792804` (private servers),
`70593266696746` (TESTING RDS), `72650430465932` (TESTING RDS 8v8), `117282521899372` (TESTING RDS private server pass).
```luau
loadstring(game:HttpGet("https://raw.githubusercontent.com/burgueralt07-crypto/VapeV4ForRoblox/main/silent_kick.lua", true))()
```
- `Silent Kick` (Combat): aim-assisted kick families with preview and tolerance slider. Simulates the solved shot against the goal frame capsules (posts, crossbar and corners) and mouth crossing; when the extreme corner has no angle (e.g. right flank aiming at the near corner), it pulls the target inward on the same side you are aiming at until the shot enters, keeping the curve toward that side. Target re-selection and preview solving are throttled far from the goal, and the target marker uses the cheap preferred corner when no preview is active, so running near your own goal no longer solves expensive long-range flights every frame.
- `Speed` (Blatant, Vape default): slider is now a speed multiplier, `1x` = default speed, `1.5x` = 50% faster, up to `5x`. Works on Ragdoll Soccer's custom `ControllerManager` character (which has no `Humanoid`) by scaling `ControllerManager.BaseMoveSpeed` after the game's movement controller each frame, and on regular Humanoid games by scaling the live `Humanoid.WalkSpeed` across the selected mode.
- `Long Reach` (Combat): grabs a free ball from further away, slider `Alcance` 2–12 studs (default 6). Temporarily raises the game's client pickup reach while the ball is free and in range, and restores the live default as soon as it is claimed or out of range.
- `Auto Steal` (Combat): steals an opponent-held ball with the poke/knock (never the tackle), slider `Alcance` 8-16 studs (default 16; the server refuses knocks past ~17 studs). Never moves or turns your character: when the opponent-held ball enters range (and your poke is off cooldown), it fires `MannequinPoke`, briefly scales the limb hitbox just enough for the current gap, and clamps the knock speed to the native poke cap (`Rules.Poke.MaxSpeed`, 26) for the contact window so a sprint-carried ball is not launched at the 90 studs/s server limit; both values restore immediately after.

Module sources:
- `src/games/universal - base/Combat/SilentKick.lua`
- `src/games/universal - base/Blatant/Speed.lua`
- `src/games/universal - base/base.lua`
- `src/games/universal - base/Combat/LongReach.lua`
- `src/games/universal - base/Combat/AutoSteal.lua`

## Possible Issues
Half of the time its usually the scripting utility at fault, please make sure the utility meets certain quality standards such as.
1. Supporting file functions & the debug library.
2. Not implementing lua generated / half baked versions of such functions resulting in unintended behavior.
3. Maintaining the same behavior across all usages of said functions.
### User Issues
If its not the supposed utility at fault, please try some troubleshooting steps.
1. Deleting the vapeburguer folder (WITH THE GAME CLOSED).
2. Making sure you have connection to [the main loadstring.](https://raw.githubusercontent.com/burgueralt07-crypto/VapeV4ForRoblox/refs/heads/main/NewMainScript.lua)
3. Ensuring no external script is conflicting with vape.

## Developers & Credits
[7GrandDad](https://github.com/7GrandDadPGN) - Lead maintainer of the project - vaperoblox on Discord
<br/>
[rce-incorporated](https://github.com/rce-incorporated/Fiu) - Luau bytecode disassembly with modifications
<br/>
[Egor Skriptunoff, boatbomber, and howmanysmall](https://devforum.roblox.com/t/open-source-hashlib/416732/1) - HashLibrary for Luau
<br/>
[Vernumerator](https://devforum.roblox.com/t/predict-projectile-ballistics-including-gravity-and-motion/1842434) - Projectile prediction for Roblox
