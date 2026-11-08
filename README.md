# دوّار (Dawwar)

محوّل ملفات مجاني لـ macOS. بتسحب أي ملف من الـ Finder وانت ضاغط زر، فبيطلع دولاب حوالين الماوس، وبتفلت الملف على اللي بدك ياه.

A free, offline macOS file converter. Drag a file from Finder while holding a key, and a wheel appears around the pointer.

![Dawwar](docs/preview.jpg)

| الزر | الدولاب |
|---|---|
| ⇧ Shift | **صيغ**: صور، فيديو، صوت، PDF، مستندات، أرشيف، ترجمات |
| ⌃ Control | **إجراءات**: AirDrop، تعويم، نسخ/نقل، نسخ المسار، Terminal، ZIP، معاينة |
| ⌘ Command | **أدوات**: قص، ضغط لحجم، إزالة الخلفية، قراءة النص، دمج/تقسيم/ترتيب PDF… |

- كل شي بيصير على الجهاز، وما في ولا ملف بينرفع.
- بيعيش بشريط القوائم، وبيفتح مع تشغيل الماك، وبالخلفية بيستهلك 0% من المعالج.
- كليك يمين بالـ Finder ← خدمات ← «حوّل بـ دوّار».

## Build

Needs macOS 15+ and the Xcode Command Line Tools.

```bash
./build.sh              # build, install to /Applications, launch
./build.sh --no-install # build only (.build/Dawwar.app)
```

Optional (adds MP3, OGG, OPUS, MKV, WEBM, AVI, WMV, WEBP):

```bash
brew install ffmpeg webp
```
