# Bottles on Ubuntu 24.04
## Windows Software Installation & Usage Guide

**Purpose:** Run multiple Windows `.exe` and `.msi` applications on Ubuntu 24.04 using Bottles and Wine.

---

## 1. What is Bottles?

Bottles is a graphical application that manages Windows compatibility environments using Wine.

It allows you to:
- Install Windows applications on Ubuntu.
- Run multiple Windows applications simultaneously.
- Create separate environments for different applications.
- Configure Windows versions and Wine runners.
- Install Windows dependencies such as Visual C++ runtimes and .NET components.
- Manage application files and configurations independently.

**Recommended approach:** Use one Bottle per application when compatibility or dependencies differ.

## 2. System Requirements

- Ubuntu 24.04 LTS
- Internet connection
- Flatpak
- Sufficient RAM and storage
- Windows `.exe` or `.msi` installer

## 3. Install Flatpak

Update Ubuntu:

```bash
sudo apt update
sudo apt upgrade -y
```

Install Flatpak:

```bash
sudo apt install flatpak -y
```

Add the Flathub repository:

```bash
flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo
```

Verify:

```bash
flatpak --version
```

## 4. Install Bottles

Install Bottles from Flathub:

```bash
flatpak install flathub com.usebottles.bottles
```

Launch Bottles:

```bash
flatpak run com.usebottles.bottles
```

Alternatively, open Applications and search for Bottles.

**Note:** Restart your computer or log out and back in if the desktop does not initially recognize newly installed Flatpak applications.

## 5. Initial Bottles Configuration

On the first launch:

1. Open Bottles.
2. Complete the initial setup.
3. Allow Bottles to download the required components.
4. Open Preferences.
5. Check that a compatible Wine runner is available.

Bottles manages Wine runners internally. You generally do not need to install system Wine separately.

## 6. Create a New Bottle

A Bottle is an isolated Windows compatibility environment.

Steps:

1. Click the `+` or Create New Bottle option.
2. Enter a Bottle name.
3. Select the environment type.
4. Choose Application for normal Windows desktop software.
5. Create the Bottle.
6. Wait for the initial environment setup.

Example naming convention:

| Bottle Name | Purpose |
|---|---|
| Accounting | Accounting software |
| Inventory | Inventory management |
| ERP | Custom ERP application |
| Office | Office applications |
| Utilities | Other Windows utilities |

**Recommendation:** Create separate Bottles for applications with conflicting dependencies or different configuration requirements.

## 7. Install Windows Software (.exe)

Suppose the installer is:

```text
mysoftware.exe
```

And it is located in:

```text
/home/nazmul/Downloads/
```

Installation procedure:

1. Open Bottles.
2. Select the relevant Bottle.
3. Click Run Executable.
4. Browse to the `.exe` installer.
5. Select the installer.
6. Follow the Windows installation wizard.
7. Complete installation.

The application should now be available in the Bottle's Programs section.

## 8. Install Windows Software (.msi)

For an MSI installer:

1. Open the relevant Bottle.
2. Select Run Executable.
3. Select the `.msi` installer.
4. Follow the installation wizard.

Alternatively, use the Bottle's command-line environment:

```bash
wine msiexec /i application.msi
```

Use this command only inside the appropriate Bottle environment, not directly in the Ubuntu terminal unless system Wine is intentionally configured.

## 9. Run Installed Applications

To launch an application:

1. Open Bottles.
2. Select the Bottle.
3. Locate the installed application under Programs.
4. Click Run.

You can also use Run Executable to launch an application executable directly.

For example:

```text
Program Files/
    MySoftware/
        mysoftware.exe
```

## 10. Run Multiple Applications Simultaneously

You can run applications from different Bottles at the same time.

Example:

- Accounting.exe from Accounting Bottle.
- Inventory.exe from Inventory Bottle.
- ERP.exe from ERP Bottle.

Each application runs in its own Wine environment.

Performance depends on:
- Available RAM.
- CPU resources.
- GPU requirements.
- Application compatibility.
- Background processes.

## 11. Windows Dependencies

Some Windows applications require additional runtime components.

Common examples:

| Dependency | Purpose |
|---|---|
| Visual C++ Redistributable | Microsoft C/C++ runtime |
| .NET Framework | Applications built using older .NET |
| .NET Desktop Runtime | Modern .NET desktop applications |
| DirectX components | Windows graphics and multimedia |
| Core Fonts | Windows font compatibility |

To install dependencies:

1. Open the relevant Bottle.
2. Find Dependencies.
3. Search for the required component.
4. Install it.
5. Restart the application.

**Important:** Do not install random dependencies. Check the software vendor's requirements first.

## 12. Access Linux Files

Your Linux files can be accessed through Bottles if the relevant folder permissions are granted.

Example:

```bash
flatpak override --user \
  --filesystem=xdg-download \
  com.usebottles.bottles
```

Other useful folders:

```text
/home/nazmul/Downloads/
/home/nazmul/Documents/
/home/nazmul/Desktop/
```

Avoid granting unrestricted filesystem access unless required.

## 13. Backup Bottles

Back up your Bottles data regularly.

The usual Flatpak data directory is:

```text
~/.var/app/com.usebottles.bottles/
```

Back up the entire directory:

```bash
mkdir -p ~/Bottles-Backups

cp -a ~/.var/app/com.usebottles.bottles \
  ~/Bottles-Backups/
```

For a more convenient compressed backup:

```bash
tar -czf ~/Bottles-Backups/bottles-backup.tar.gz \
  -C ~/.var/app \
  com.usebottles.bottles
```

**Important:** Close Bottles before backing up. Preserve the original backup before restoring or modifying environments.

## 14. Troubleshooting

### Problem: Application does not start

Possible solutions:
- Check the application compatibility.
- Try another Wine runner.
- Check the required dependencies.
- Run the application from Bottles and inspect its logs.

### Problem: Missing DLL error

Install the required runtime or dependency through Bottles.

Do not download DLL files from untrusted websites.

### Problem: Application crashes

Try:
- A different Wine runner.
- A fresh Bottle.
- Checking the application logs.
- Disabling unnecessary compatibility settings.

### Problem: Installer cannot access files

Check Flatpak filesystem permissions.

### Problem: Application requires Windows drivers

Wine generally cannot load Windows kernel drivers. Use a Windows virtual machine if the application requires them.

## 15. Update Bottles

Update all Flatpak applications:

```bash
flatpak update
```

Check Bottles version:

```bash
flatpak info com.usebottles.bottles
```

## 16. Uninstall Bottles

If you want to uninstall Bottles:

```bash
flatpak uninstall com.usebottles.bottles
```

To remove its application data as well:

```bash
flatpak uninstall --delete-data com.usebottles.bottles
```

**Warning:** The second command deletes Bottles' saved environments and application data. Back up first.

## 17. Useful Commands Reference

| Task | Command |
|---|---|
| Launch Bottles | `flatpak run com.usebottles.bottles` |
| Update Bottles | `flatpak update com.usebottles.bottles` |
| Check version | `flatpak info com.usebottles.bottles` |
| List Flatpak apps | `flatpak list` |
| Check permissions | `flatpak info --show-permissions com.usebottles.bottles` |
| Backup data | `cp -a ~/.var/app/com.usebottles.bottles ~/Bottles-Backups/` |
| Uninstall | `flatpak uninstall com.usebottles.bottles` |

---

## 18. Recommended Best Practices

1. Use one Bottle per application when dependencies differ.
2. Keep application installers in a dedicated directory.
3. Back up Bottles before changing Wine runners or major configurations.
4. Do not install unnecessary dependencies.
5. Use trusted Windows software installers.
6. Keep Ubuntu and Flatpak updated.
7. Test software compatibility before relying on it for business operations.
8. Use a Windows VM for applications that require genuine Windows services, drivers, or unsupported functionality.

**Official Resources:**

- Bottles: https://usebottles.com/
- Documentation: https://usebottles.com/docs/
- Flathub: https://flathub.org/apps/com.usebottles.bottles
- Wine: https://www.winehq.org/

**End of Guide**
