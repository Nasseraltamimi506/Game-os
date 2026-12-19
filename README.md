# GameOS

**GameOS** is a light gaming Linux (Debian 13 + XFCE) that you can build as a bootable, installable ISO. A GitHub Actions workflow builds the ISO in the cloud, so no Linux machine is needed. There is also a setup script that turns an existing Ubuntu 24.04 into a gaming system.

> ⚠️ **Status: untested.** The build files have only been syntax-checked, and the ISO has never been built or booted. The first build may fail. If it does, download the `build-log` artifact from the workflow run and use it to fix the problem.

<div dir="rtl">

# GameOS — نظام ألعاب خفيف

نظام ألعاب مبني على **Debian 13** بسطح مكتب **XFCE** الخفيف، تبنيه على شكل ملف ISO تكتبه على فلاش وتنصّبه. البناء يتم تلقائيًا على GitHub، فما تحتاج جهاز لينكس.

> ⚠️ **الحالة: لم يُجرَّب.** تم فحص صياغة ملفات البناء فقط، ولم يُبنَ الـ ISO ولم يُشغَّل من قبل. ممكن يفشل أول بناء. إذا فشل، نزّل ملف السجل `build-log` من صفحة التشغيل واستخدمه لإصلاح المشكلة.

## الملفات

| الملف | الوظيفة |
|---|---|
| `build-iso.sh` | يولّد إعدادات live-build ويبني الـ ISO |
| `.github/workflows/build-iso.yml` | يشغّل البناء على GitHub (الملف نفسه اسمه `build-iso.yml` وتنشئه في هذا المسار) |
| `gameos-setup.sh` | بديل: سكربت يحوّل أوبونتو 24.04 المنصّب إلى نظام ألعاب (بدون ISO) |

## الشكل

- ثيم داكن **Arc-Dark** وأيقونات **Papirus** وخطوط **Inter** و**JetBrains Mono**.
- خلفية سطح المكتب وشاشة الدخول وشاشة الإقلاع (Plymouth) وقائمة GRUB بهوية GameOS (نيون داكن). الصور تتولّد أثناء البناء بكود Python داخل `build-iso.sh`، فما تحتاج ملفات صور إضافية.
- الاسم **GameOS** بدل Debian في قائمة الإقلاع والنظام (`/etc/os-release`)، واسم الجهاز `gameos`.
- التغيير شكلي: النظام تحته ما زال Debian (الحزم وapt والنواة). تُرك `ID=debian` عمدًا حتى لا تنكسر البرامج اللي تتحقق من التوزيعة. وقد يظهر اسم Debian في نص المنصّب نفسه.
- ما جُرّب على جهاز فعلي. إذا ظهر شي مكسور (ثيم، خط، شاشة إقلاع)، الباقي يشتغل بالإعدادات الافتراضية.

## بناء الـ ISO على GitHub

1. ارفع `README.md` و`build-iso.sh` و`gameos-setup.sh` إلى المستودع (Add file ← Upload files).
2. أنشئ ملف الـ workflow: Add file ← **Create new file**، واكتب في خانة الاسم بالضبط `.github/workflows/build-iso.yml` (الشرطات المائلة تنشئ المجلدات تلقائيًا)، والصق محتوى ملف `build-iso.yml`، ثم Commit.
3. يفضّل أن يكون المستودع **Public**. حجم الـ ISO كبير (عدة قيقا) والمستودعات الخاصة المجانية مساحة التخزين فيها محدودة، فقد لا يكفي.
4. افتح تبويب **Actions** ← **Build GameOS ISO** ← **Run workflow**.
5. انتظر حتى ينتهي (غالبًا ما بين نصف ساعة وساعة ونصف، وهذا تقدير). افتح صفحة التشغيل ونزّل **gameos-iso** من قسم Artifacts. ينزل ملف zip، فكّه وستجد ملف `.iso`.
6. اكتبه على فلاش USB (8 قيقا أو أكثر) بـ **Rufus**. إذا ما أقلع، أعد كتابته واختر وضع **DD Image**.

إذا فشل البناء، نزّل **build-log** من نفس الصفحة وأرسله لمن يصلح المشكلة.

## استخدام النظام

- الإقلاع من الفلاش يفتح النظام الحي بالمستخدم `user` وكلمة السر `live`.
- للتنصيب على القرص اختر **Install** من قائمة الإقلاع.
- بعد التنصيب شغّل `sudo gameos-extras` (يحتاج إنترنت) لتركيب GeForce NOW وPrism Launcher إذا لم يتركّبا أثناء البناء.
- الأوامر `gameos-check` و`sudo gameos-fortnite-check` تفحص النظام.

ما يضمّه النظام: Steam وGameMode وMangoHud وGamescope (كل واحد يُركَّب إن كان متوفرًا) وتعريفات Vulkan/Mesa، وEpic Games Launcher، وzram، وإعدادات أداء للألعاب.

## فورتنايت

يعمل فورتنايت على لينكس حاليًا بنسخة تجريبية (Beta) عبر Epic Games Launcher وحماية Easy Anti-Cheat v2 الجديدة، بشروط صارمة:

- **Secure Boot** مفعّل من البايوس
- **TPM 2.0** مفعّل (يُسمّى fTPM أو PTT في بعض الأجهزة)
- **IOMMU** مفعّل (VT-d في إنتل، AMD-Vi في AMD)
- النواة وأي تعريف خارجي موقّعة من جهة معروفة. نواة Debian موقّعة بمفتاح Debian المعروف. لكن **تعريف NVIDIA في Debian يُبنى على جهازك (DKMS) بمفتاح ذاتي، وترفضه الحماية**، فمع كروت NVIDIA غالبًا لن يعمل فورتنايت على هذا النظام. مع كروت AMD وإنتل لا توجد هذه المشكلة. (أوبونتو يوفّر تعريف NVIDIA موقّعًا من Canonical، وهذا سبب وجود السكربت البديل `gameos-setup.sh`.)
- المسابقات (Tournaments) غير مدعومة، وكذلك Steam Deck وSteamOS.

الإعدادات المضبوطة: `lockdown=integrity` وBPF LSM وتعطيل kexec وIOMMU بدون passthrough. بعد التنصيب شغّل `sudo gameos-fortnite-check` ليبيّن أي شرط ناقص. هذه الإعدادات مأخوذة من مقالات صحفية تلخّص متطلبات Epic، وليس من دليل Epic الرسمي ([easy.ac](https://easy.ac))، فراجع الدليل لأن الشروط قد تتغير. تنطبق على كل إدخالات الإقلاع، وللتراجع عنها احذف `/etc/default/grub.d/99-gameos.cfg` ثم شغّل `sudo update-grub`.

## كود (Call of Duty)

لعبة كود على الكمبيوتر **لا تعمل على لينكس**، لأن حماية Ricochet غير متوافقة معه في كل الإصدارات. البديل هو **GeForce NOW**: لعب سحابي تعمل فيه اللعبة على سيرفرات NVIDIA، وله تطبيق رسمي للينكس. يركّبه الأمر `gameos-extras`. بعد التنصيب افتح **GeForce NOW**، سجّل دخول بحساب NVIDIA، واربط حساب المتجر الذي فيه لعبتك (مثل Steam). المتطلبات: اتصال بسرعة 15 ميغابت تقريبًا أو أكثر، ورام 4 قيقا، وMesa بإصدار 24.2.8 أو أحدث (أو تعريف NVIDIA 580.126.07 أو أحدث). توفّر كل إصدارات كود على الخدمة لم يُتحقق منه، فراجع قائمة الألعاب داخل التطبيق.

*كود موبايل* غير مشمول: لم يُتحقق من عمله على لينكس عبر محاكي أندرويد.

## البديل: أوبونتو 24.04 المنصّب

```bash
sudo bash gameos-setup.sh            # النسخة الخفيفة
sudo bash gameos-setup.sh --full     # مع Lutris وWine وHeroic وDiscord
sudo bash gameos-setup.sh --xfce     # مع سطح مكتب XFCE بجانب جنوم
```

</div>
