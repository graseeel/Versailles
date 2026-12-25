# How to install Versailles on Windows

Versailles does not have a **digital signature** (a paid certificate that confirms to Windows who published the app). Because of that, your browser and Windows show warnings before letting the installer open. This is expected — it does not mean the file contains a virus.

Follow the steps below only if you downloaded the installer straight from the official Versailles releases page.

**What it takes:** Windows 10 version 1709 or later, or Windows 11, on a PC with a 64-bit Intel or AMD processor. With an ARM processor, it needs Windows 11. On a PC that cannot run it, the installer says so and installs nothing.

---

## 1. Download the file

Download `Versailles-Setup-<version>.exe` and the SHA-256 code published next to it.

- **In Microsoft Edge:** if a notice says the file isn't commonly downloaded, hover over it in your downloads list, click **…** (More actions) → **Keep** → **Show more** → **Keep anyway**.
- **In Google Chrome:** if the download stops with an uncommon or suspicious file warning, open your downloads (`Ctrl+J` or the arrow icon in the top-right corner), click **…** next to the file, and choose **Keep** → **Keep anyway**.

## 2. Check that the file is ours (optional)

If you want to be sure the file you downloaded is the exact one we published, open the folder where it is saved, right-click an empty area → **Open in Terminal** (or **PowerShell**), and run:

```powershell
Get-FileHash .\Versailles-Setup-<version>.exe -Algorithm SHA256
```

Compare the long code shown under `Hash` with the code published next to the download. Uppercase and lowercase letters mean the same thing. If it does not match, **delete the file** and download it again.

## 3. Open the installer

Double-click `Versailles-Setup-<version>.exe`.

Windows may show a blue screen titled **"Windows protected your PC"**.

1. Click the **More info** link.

![Initial Windows SmartScreen warning: "Windows protected your PC", "More info" link, and "Don't run" button](figuras/smartscreen-aviso-en.png)

2. Check that the **App** line matches `Versailles-Setup-<version>.exe`. The **Publisher** line says **Unknown publisher** because the app does not have a digital signature.
3. Click **Run anyway**.

![Expanded Windows SmartScreen warning: "App: Versailles-Setup-0.0.3.exe", "Publisher: Unknown publisher", and "Run anyway" button](figuras/smartscreen-executar-en.png)

*(If Windows shows an older gray window titled **"Open File - Security Warning"** saying **Unknown Publisher**, click **Run**.)*

After that, follow the installer screens as usual. Versailles installs only for your account — **it does not ask for an administrator password**.

## 4. First launch

When the installer finishes, keep **Launch Versailles** checked and click **Finish**.

- The Versailles icon sits near the clock, on the taskbar.
- The first time it opens, it opens the initial setup.

## 5. What if "Smart App Control" blocks it?

On some newer Windows 11 PCs, a feature called **Smart App Control** comes turned on by default. According to [Microsoft's official documentation](https://support.microsoft.com/en-us/windows/smart-app-control-frequently-asked-questions-285ea03d-fa88-4d56-882e-6698afdb7003), when it blocks an app without a digital signature:

- there is **no "Run anyway" button**;
- there is **no way** to allow just one app through.

If this happens on your PC, **do not turn off your antivirus or Windows protection**. On that PC Versailles cannot be installed yet, and we want to hear about it: open a report at [github.com/graseeel/Versailles/issues](https://github.com/graseeel/Versailles/issues).

---

*About the screenshots: both images above were captured on Windows using a test installer. The Edge, Chrome, and Smart App Control warnings could not be captured on the test machine and are described in text only.*
