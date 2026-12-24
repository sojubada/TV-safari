# 1.4.7 (27)

First build with the fixes from the 300-site survey. Checked on the tvOS 16.4 simulator only; published to check it on a real Apple TV (tvOS 16.6). Built from branch `claude/site-survey-fixes`, not merged into `main`.

## Changes, switches and commits (newest first; revert in this order)

| Change | Switch | Commit |
|---|---|---|
| Media gate also for `Audio()`, shadow roots, `preload` | Settings > Video Playback > Start Videos Only When Clicked | 7031c5e, 6b5d5c4 |
| Phone page after 403, 405, 429 | Settings > Compatibility > lighten heavy sites | b70645e, 6b5d5c4 |
| A left page cannot replace the asked address | none | 6b5d5c4 and the commit after 1.4.7 was numbered |
| Loads by navigation object, media gate, Back past bounces, site exceptions | gate as above; Reset This Site's Exceptions | 13ce9e4 |
| Pages opened without `color-mix()` after a death | Reset This Site's Exceptions | 25b38d2 |
| `www.` when a bare domain never answers | none | ba409ae |
| History kept when a web view is replaced | none | 8557584 |
| Back closes page pop-ups, prompts hidden | Settings > Compatibility | 18b104c |
| WebP repair, media off after a death, load errors | Settings > Compatibility | 9bcefe3 |

To go back: install v1.4.6.

## To check on the device

1. `page.kakao.com` and `github.com`: open, wait 20 s. Does the page reload by itself or does a notice about videos appear? The log then has `media-process` or `CRASH`.
2. `github.com`, `pressian.com`: are pictures shown? The log line `image-fallback` counts the repaired ones.
3. YouTube and Naver News: does a video start with one click?
4. Back on a page with a pop-up (`yanolja.com`): the pop-up closes, the page stays.
5. `x.com`, then `github.com`: GitHub opens.
