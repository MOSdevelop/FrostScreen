@echo off
chcp 65001 >nul
setlocal EnableExtensions
set "FROST_SELF=%~f0"
set "WORK_TMP=%TEMP%"
if not defined WORK_TMP set "WORK_TMP=%LOCALAPPDATA%\Temp"
if not exist "%WORK_TMP%" mkdir "%WORK_TMP%" >nul 2>&1
if not exist "%WORK_TMP%" set "WORK_TMP=%~dp0"
set "FROST_SETUP_CS=%WORK_TMP%\FrostScreenSetup_%RANDOM%_%RANDOM%.cs"
set "FROST_APP_CS=%WORK_TMP%\FrostScreenApp_%RANDOM%_%RANDOM%.cs"
set "FROST_SETUP_EXE=%WORK_TMP%\FrostScreenSetup_%RANDOM%_%RANDOM%.exe"
set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS_EXE%" set "PS_EXE=powershell.exe"

set "CSC=%SystemRoot%\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
set "WPF=%SystemRoot%\Microsoft.NET\Framework64\v4.0.30319\WPF"
set "FX=%SystemRoot%\Microsoft.NET\Framework64\v4.0.30319"

if not exist "%CSC%" (
    set "CSC=%SystemRoot%\Microsoft.NET\Framework\v4.0.30319\csc.exe"
    set "WPF=%SystemRoot%\Microsoft.NET\Framework\v4.0.30319\WPF"
    set "FX=%SystemRoot%\Microsoft.NET\Framework\v4.0.30319"
)

if not exist "%CSC%" (
    echo FrostScreen Installer requires .NET Framework 4.x, which was not found on this PC.
    pause
    exit /b 1
)

echo Opening FrostScreen Installer (1-2 seconds)...
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -Command "& { $m1 = '//__FROSTSCREEN_' + 'SETUP_START__'; $m2 = '//__FROSTSCREEN_' + 'APP_START__'; $lines = @(Get-Content -LiteralPath $env:FROST_SELF -Encoding UTF8 -ReadCount 0); $i1 = -1; $i2 = -1; for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -eq $m1) { $i1 = $i } elseif ($lines[$i] -eq $m2) { $i2 = $i; break } }; if ($i1 -lt 0 -or $i2 -le ($i1 + 1) -or ($i2 + 1) -ge $lines.Count) { exit 2 }; Set-Content -LiteralPath $env:FROST_SETUP_CS -Value ($lines[($i1 + 1)..($i2 - 1)]) -Encoding UTF8; Set-Content -LiteralPath $env:FROST_APP_CS -Value ($lines[($i2 + 1)..($lines.Count - 1)]) -Encoding UTF8 }"

if errorlevel 1 (
    echo Could not prepare FrostScreen installer files.
    pause
    exit /b 1
)
if not exist "%FROST_SETUP_CS%" (
    echo FrostScreenSetup.cs could not be written to "%WORK_TMP%".
    pause
    exit /b 1
)

"%CSC%" /nologo /target:winexe /codepage:65001 /utf8output /optimize+ /out:"%FROST_SETUP_EXE%" /reference:"%WPF%\PresentationFramework.dll" /reference:"%WPF%\PresentationCore.dll" /reference:"%WPF%\WindowsBase.dll" /reference:"%FX%\System.Xaml.dll" /reference:"%FX%\System.Windows.Forms.dll" /reference:"%FX%\System.Drawing.dll" "%FROST_SETUP_CS%"

if errorlevel 1 (
    echo Could not build FrostScreen Setup Wizard.
    del "%FROST_SETUP_CS%" >nul 2>&1
    del "%FROST_APP_CS%" >nul 2>&1
    pause
    exit /b 1
)

del "%FROST_SETUP_CS%" >nul 2>&1
start "" "%FROST_SETUP_EXE%" "%FROST_APP_CS%" "%FROST_SELF%"
if errorlevel 1 (
    ping -n 2 127.0.0.1 >nul 2>&1
    start "" "%FROST_SETUP_EXE%" "%FROST_APP_CS%" "%FROST_SELF%"
)
if errorlevel 1 (
    echo Could not launch FrostScreen Setup Wizard.
    pause
    exit /b 1
)
exit /b
//__FROSTSCREEN_SETUP_START__
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;
using Microsoft.Win32;
using Drawing = System.Drawing;

namespace FrostScreenSetupWizard
{
    public class SetupWindow : Window
    {
        private const string SummarySpec = "Winter Snow | 680 flakes | Circle | Penguin Duo | Manual sweep";
        private const string UninstallRegKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\FrostScreen";
        private const string RunRegKey = @"Software\Microsoft\Windows\CurrentVersion\Run";

        private string _appCsPath;
        private readonly string _selfBatPath;
        private readonly string _installDir;
        private readonly string _exePath;
        private readonly string _stageExePath;
        private readonly string _icoPath;
        private readonly string _uninstallBatPath;
        private readonly object _logLock = new object();
        private StringBuilder _cscOutBuf = new StringBuilder();
        private StringBuilder _cscErrBuf = new StringBuilder();

        private readonly Border[] _stepDots = new Border[4];
        private readonly TextBlock[] _stepNums = new TextBlock[4];
        private readonly TextBlock[] _stepLbls = new TextBlock[4];
        private readonly StackPanel[] _panels = new StackPanel[4];

        private Button _btnUninstall;
        private Button _btnBack;
        private Button _btnPrimary;

        private Border _existingBanner;
        private CheckBox _chkDesktop;
        private CheckBox _chkStartMenu;
        private CheckBox _chkStartup;
        private CheckBox _chkLaunch;

        private TextBlock _txtInstallHeading;
        private TextBlock _txtProgressStatus;
        private ProgressBar _progressBar;
        private Border _errorBox;
        private TextBlock _txtError;

        private TextBlock _txtDoneTitle;
        private TextBlock _txtDoneSub;
        private Border _summaryTipBox;

        private int _step = 0;
        private bool _isUninstalling = false;
        private Process _compileProc = null;
        private DispatcherTimer _timer;
        private double _animProgress = 42.0;

        public SetupWindow(string appCsPath, string selfBatPath)
        {
            _appCsPath = appCsPath;
            _selfBatPath = selfBatPath;
            string localApp = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (string.IsNullOrEmpty(localApp))
            {
                localApp = Environment.GetEnvironmentVariable("LOCALAPPDATA") ?? System.IO.Path.GetTempPath();
            }
            _installDir = System.IO.Path.Combine(System.IO.Path.Combine(localApp, "Programs"), "FrostScreen");
            _exePath = System.IO.Path.Combine(_installDir, "FrostScreen.exe");
            _stageExePath = System.IO.Path.Combine(_installDir, "FrostScreen.stage.exe");
            _icoPath = System.IO.Path.Combine(_installDir, "FrostScreen.ico");
            _uninstallBatPath = System.IO.Path.Combine(_installDir, "Uninstall-FrostScreen.bat");

            Title = "Install FrostScreen";
            Width = 668;
            Height = 460;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            ResizeMode = ResizeMode.CanMinimize;
            Background = BrushHex("#0B0D12");
            Foreground = BrushHex("#F4F4F5");
            FontFamily = new FontFamily("Segoe UI");

            _timer = new DispatcherTimer();
            _timer.Interval = TimeSpan.FromMilliseconds(60);
            _timer.Tick += OnCompileTimerTick;

            Closed += (s, e) =>
            {
                try
                {
                    if (!string.IsNullOrEmpty(_appCsPath) && File.Exists(_appCsPath))
                    {
                        File.Delete(_appCsPath);
                    }
                }
                catch { }
            };

            BuildUi();
            ShowStep(0);
        }

        private static SolidColorBrush BrushHex(string hex)
        {
            return (SolidColorBrush)new BrushConverter().ConvertFromString(hex);
        }

        private Button MakeButton(string text, bool primary)
        {
            var normalBg = BrushHex(primary ? "#F4F4F5" : "#1B202C");
            var hoverBg = BrushHex(primary ? "#FFFFFF" : "#272E3D");
            var btn = new Button
            {
                Content = text,
                Padding = new Thickness(primary ? 18 : 16, 7, primary ? 18 : 16, 7),
                FontSize = 12.5,
                FontWeight = primary ? FontWeights.SemiBold : FontWeights.Medium,
                Background = normalBg,
                Foreground = BrushHex(primary ? "#09090B" : "#E4E4E7"),
                BorderBrush = BrushHex(primary ? "#F4F4F5" : "#2E3544"),
                BorderThickness = new Thickness(1),
                Cursor = Cursors.Hand
            };

            var tpl = new ControlTemplate(typeof(Button));
            var bd = new FrameworkElementFactory(typeof(Border));
            bd.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Button.BackgroundProperty));
            bd.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Button.BorderBrushProperty));
            bd.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Button.BorderThicknessProperty));
            bd.SetValue(Border.CornerRadiusProperty, new CornerRadius(6));
            bd.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Button.PaddingProperty));
            var cp = new FrameworkElementFactory(typeof(ContentPresenter));
            cp.SetValue(ContentPresenter.HorizontalAlignmentProperty, HorizontalAlignment.Center);
            cp.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
            bd.AppendChild(cp);
            tpl.VisualTree = bd;
            btn.Template = tpl;
            btn.MouseEnter += (s, e) => btn.Background = hoverBg;
            btn.MouseLeave += (s, e) => btn.Background = normalBg;
            return btn;
        }

        private void BuildUi()
        {
            var rootGrid = new Grid();
            rootGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(210) });
            rootGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            Content = rootGrid;

            // Left Stepper Sidebar
            var sidebar = new Border
            {
                Background = BrushHex("#0E1117"),
                BorderBrush = BrushHex("#1E2430"),
                BorderThickness = new Thickness(0, 0, 1, 0),
                Padding = new Thickness(20, 22, 20, 22)
            };
            Grid.SetColumn(sidebar, 0);
            rootGrid.Children.Add(sidebar);

            var sideDock = new DockPanel { LastChildFill = false };
            sidebar.Child = sideDock;

            var sideTop = new StackPanel();
            DockPanel.SetDock(sideTop, Dock.Top);
            sideDock.Children.Add(sideTop);

            var brandRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 24) };
            var logoBox = new Border
            {
                Width = 38,
                Height = 38,
                CornerRadius = new CornerRadius(9),
                Background = BrushHex("#131B2B"),
                BorderBrush = BrushHex("#38BDF8"),
                BorderThickness = new Thickness(1.2)
            };
            var logoCanvas = new Canvas { Width = 36, Height = 36 };
            var iceStroke = BrushHex("#BAE6FD");
            logoCanvas.Children.Add(new Line { X1 = 18, Y1 = 8, X2 = 18, Y2 = 28, Stroke = iceStroke, StrokeThickness = 2, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round });
            logoCanvas.Children.Add(new Line { X1 = 9.3, Y1 = 13, X2 = 26.7, Y2 = 23, Stroke = iceStroke, StrokeThickness = 2, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round });
            logoCanvas.Children.Add(new Line { X1 = 26.7, Y1 = 13, X2 = 9.3, Y2 = 23, Stroke = iceStroke, StrokeThickness = 2, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round });
            logoBox.Child = logoCanvas;
            brandRow.Children.Add(logoBox);

            var brandText = new StackPanel { Margin = new Thickness(11, 1, 0, 0), VerticalAlignment = VerticalAlignment.Center };
            brandText.Children.Add(new TextBlock { Text = "FrostScreen", FontSize = 15, FontWeight = FontWeights.Bold, Foreground = Brushes.White });
            brandText.Children.Add(new TextBlock { Text = "Windows Setup · v2.0", FontSize = 11, Foreground = BrushHex("#94A3B8") });
            brandRow.Children.Add(brandText);
            sideTop.Children.Add(brandRow);

            string[] stepNames = new string[] { "Introduction", "Install Options", "Installing", "Summary" };
            for (int i = 0; i < 4; i++)
            {
                var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, i < 3 ? 14 : 0) };
                var dot = new Border
                {
                    Width = 20,
                    Height = 20,
                    CornerRadius = new CornerRadius(10),
                    Background = BrushHex("#1E2430"),
                    VerticalAlignment = VerticalAlignment.Center
                };
                var num = new TextBlock
                {
                    Text = (i + 1).ToString(),
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = BrushHex("#94A3B8"),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                };
                dot.Child = num;
                var lbl = new TextBlock
                {
                    Text = stepNames[i],
                    Margin = new Thickness(10, 0, 0, 0),
                    FontSize = 12.5,
                    Foreground = BrushHex("#71717A"),
                    VerticalAlignment = VerticalAlignment.Center
                };
                row.Children.Add(dot);
                row.Children.Add(lbl);
                sideTop.Children.Add(row);

                _stepDots[i] = dot;
                _stepNums[i] = num;
                _stepLbls[i] = lbl;
            }

            var sideNote = new TextBlock
            {
                Text = "Windows 10 / 11 App\nNo Admin Required",
                FontSize = 11,
                Foreground = BrushHex("#64748B"),
                LineHeight = 16
            };
            DockPanel.SetDock(sideNote, Dock.Bottom);
            sideDock.Children.Add(sideNote);

            // Right Content & Footer
            var rightDock = new DockPanel { Margin = new Thickness(24, 22, 24, 20) };
            Grid.SetColumn(rightDock, 1);
            rootGrid.Children.Add(rightDock);

            var footerBorder = new Border
            {
                BorderBrush = BrushHex("#1E2430"),
                BorderThickness = new Thickness(0, 1, 0, 0),
                Padding = new Thickness(0, 14, 0, 0),
                Margin = new Thickness(0, 14, 0, 0)
            };
            DockPanel.SetDock(footerBorder, Dock.Bottom);
            rightDock.Children.Add(footerBorder);

            var footerDock = new DockPanel { LastChildFill = false };
            footerBorder.Child = footerDock;

            _btnUninstall = MakeButton("Uninstall", false);
            _btnUninstall.Visibility = Visibility.Collapsed;
            _btnUninstall.Click += (s, e) => StartUninstallFlow();
            DockPanel.SetDock(_btnUninstall, Dock.Left);
            footerDock.Children.Add(_btnUninstall);

            var rightBtns = new StackPanel { Orientation = Orientation.Horizontal };
            DockPanel.SetDock(rightBtns, Dock.Right);
            _btnBack = MakeButton("Go Back", false);
            _btnBack.Margin = new Thickness(0, 0, 8, 0);
            _btnBack.Visibility = Visibility.Collapsed;
            _btnBack.Click += OnBackClicked;

            _btnPrimary = MakeButton("Continue", true);
            _btnPrimary.Click += OnPrimaryClicked;

            rightBtns.Children.Add(_btnBack);
            rightBtns.Children.Add(_btnPrimary);
            footerDock.Children.Add(rightBtns);

            var contentGrid = new Grid();
            rightDock.Children.Add(contentGrid);

            // Panel 0: Introduction
            var p0 = new StackPanel();
            p0.Children.Add(new TextBlock { Text = "Welcome to the FrostScreen Installer", FontSize = 18, FontWeight = FontWeights.Bold, Foreground = Brushes.White, Margin = new Thickness(0, 0, 0, 6) });
            p0.Children.Add(new TextBlock { Text = "Follow the quick steps below to install FrostScreen desktop snow natively on your Windows PC.", FontSize = 12.5, Foreground = BrushHex("#A1A1AA"), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 16) });

            var summaryCard = new Border { Background = BrushHex("#11141B"), BorderBrush = BrushHex("#222731"), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8), Padding = new Thickness(14, 12, 14, 12), Margin = new Thickness(0, 0, 0, 12) };
            var sumStack = new StackPanel();
            sumStack.Children.Add(new TextBlock { Text = "Included Setup", FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = BrushHex("#E4E4E7") });
            sumStack.Children.Add(new TextBlock { Text = SummarySpec, FontSize = 12.5, Foreground = BrushHex("#7DD3FC"), Margin = new Thickness(0, 4, 0, 6), TextWrapping = TextWrapping.Wrap });
            sumStack.Children.Add(new TextBlock { Text = "• Real-time snowfall, open-window drifts & clickable snowman\n• Cartoon penguin broom duo with automatic timer\n• Live Settings icon in your Windows System Tray (bottom-right)", FontSize = 11.5, Foreground = BrushHex("#A1A1AA"), LineHeight = 18 });
            summaryCard.Child = sumStack;
            p0.Children.Add(summaryCard);

            _existingBanner = new Border { Background = BrushHex("#131B2B"), BorderBrush = BrushHex("#2A4365"), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8), Padding = new Thickness(12, 10, 12, 10), Visibility = Visibility.Collapsed };
            _existingBanner.Child = new TextBlock { Text = "FrostScreen is already installed on this PC. Click Continue to update it with your new snow preset, or click Uninstall.", FontSize = 12, Foreground = BrushHex("#BAE6FD"), TextWrapping = TextWrapping.Wrap };
            p0.Children.Add(_existingBanner);
            contentGrid.Children.Add(p0);
            _panels[0] = p0;

            // Panel 1: Installation Options
            var p1 = new StackPanel { Visibility = Visibility.Collapsed };
            p1.Children.Add(new TextBlock { Text = "Installation Type & Options", FontSize = 18, FontWeight = FontWeights.Bold, Foreground = Brushes.White, Margin = new Thickness(0, 0, 0, 6) });
            p1.Children.Add(new TextBlock { Text = "Choose where shortcuts are added and whether FrostScreen starts automatically.", FontSize = 12.5, Foreground = BrushHex("#A1A1AA"), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 14) });

            var dirCard = new Border { Background = BrushHex("#11141B"), BorderBrush = BrushHex("#222731"), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8), Padding = new Thickness(14, 10, 14, 10), Margin = new Thickness(0, 0, 0, 12) };
            var dirStack = new StackPanel();
            dirStack.Children.Add(new TextBlock { Text = "Install Location (User Folder)", FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = BrushHex("#A1A1AA") });
            dirStack.Children.Add(new TextBlock { Text = _installDir, FontSize = 11.5, Foreground = BrushHex("#E4E4E7"), Margin = new Thickness(0, 3, 0, 0), TextTrimming = TextTrimming.CharacterEllipsis });
            dirCard.Child = dirStack;
            p1.Children.Add(dirCard);

            var optCard = new Border { Background = BrushHex("#11141B"), BorderBrush = BrushHex("#222731"), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8), Padding = new Thickness(14, 12, 14, 12) };
            var optStack = new StackPanel();
            _chkDesktop = new CheckBox { Content = "Create Desktop shortcut", IsChecked = true, Foreground = Brushes.White, FontSize = 12.5, Margin = new Thickness(0, 0, 0, 8) };
            _chkStartMenu = new CheckBox { Content = "Add to Start Menu & Windows Installed Apps", IsChecked = true, Foreground = Brushes.White, FontSize = 12.5, Margin = new Thickness(0, 0, 0, 8) };
            _chkStartup = new CheckBox { Content = "Start automatically when Windows signs in", IsChecked = IsStartupEnabled(), Foreground = Brushes.White, FontSize = 12.5, Margin = new Thickness(0, 0, 0, 8) };
            _chkLaunch = new CheckBox { Content = "Start snowing immediately after installation", IsChecked = true, Foreground = Brushes.White, FontSize = 12.5 };
            optStack.Children.Add(_chkDesktop);
            optStack.Children.Add(_chkStartMenu);
            optStack.Children.Add(_chkStartup);
            optStack.Children.Add(_chkLaunch);
            optCard.Child = optStack;
            p1.Children.Add(optCard);
            contentGrid.Children.Add(p1);
            _panels[1] = p1;

            // Panel 2: Installing
            var p2 = new StackPanel { Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Center };
            _txtInstallHeading = new TextBlock { Text = "Installing FrostScreen...", FontSize = 18, FontWeight = FontWeights.Bold, Foreground = Brushes.White, Margin = new Thickness(0, 0, 0, 6) };
            _txtProgressStatus = new TextBlock { Text = "Preparing installation...", FontSize = 12.5, Foreground = BrushHex("#CBD5E1"), Margin = new Thickness(0, 0, 0, 16), TextWrapping = TextWrapping.Wrap };
            _progressBar = new ProgressBar { Minimum = 0, Maximum = 100, Value = 0, Height = 10, Background = BrushHex("#181C26"), Foreground = BrushHex("#38BDF8"), BorderThickness = new Thickness(0) };
            var hint = new TextBlock { Text = "This usually takes just a couple of seconds.", FontSize = 11.5, Foreground = BrushHex("#71717A"), Margin = new Thickness(0, 10, 0, 0) };
            _errorBox = new Border { Background = BrushHex("#2A1219"), BorderBrush = BrushHex("#9F1239"), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8), Padding = new Thickness(12, 10, 12, 10), Margin = new Thickness(0, 14, 0, 0), Visibility = Visibility.Collapsed };
            _txtError = new TextBlock { FontSize = 11.5, Foreground = BrushHex("#FDA4AF"), TextWrapping = TextWrapping.Wrap };
            _errorBox.Child = _txtError;
            p2.Children.Add(_txtInstallHeading);
            p2.Children.Add(_txtProgressStatus);
            p2.Children.Add(_progressBar);
            p2.Children.Add(hint);
            p2.Children.Add(_errorBox);
            contentGrid.Children.Add(p2);
            _panels[2] = p2;

            // Panel 3: Summary
            var p3 = new StackPanel { Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Center };
            var doneRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 12) };
            var checkCircle = new Border { Width = 34, Height = 34, CornerRadius = new CornerRadius(17), Background = BrushHex("#064E3B"), BorderBrush = BrushHex("#34D399"), BorderThickness = new Thickness(1.2) };
            checkCircle.Child = new TextBlock { Text = "✓", FontSize = 17, FontWeight = FontWeights.Bold, Foreground = BrushHex("#6EE7B7"), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            doneRow.Children.Add(checkCircle);

            var doneTitles = new StackPanel { Margin = new Thickness(12, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
            _txtDoneTitle = new TextBlock { Text = "The installation was successful.", FontSize = 17, FontWeight = FontWeights.Bold, Foreground = Brushes.White };
            _txtDoneSub = new TextBlock { Text = "FrostScreen is installed and snowing on your desktop.", FontSize = 12, Foreground = BrushHex("#94A3B8") };
            doneTitles.Children.Add(_txtDoneTitle);
            doneTitles.Children.Add(_txtDoneSub);
            doneRow.Children.Add(doneTitles);
            p3.Children.Add(doneRow);

            _summaryTipBox = new Border { Background = BrushHex("#11141B"), BorderBrush = BrushHex("#222731"), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8), Padding = new Thickness(14, 12, 14, 12), Margin = new Thickness(0, 6, 0, 0) };
            _summaryTipBox.Child = new TextBlock { Text = "Tip: Click the snowflake icon in your Windows System Tray (bottom-right) anytime to customize snow density, shapes, or send the penguins out.", FontSize = 12, Foreground = BrushHex("#CBD5E1"), TextWrapping = TextWrapping.Wrap, LineHeight = 18 };
            p3.Children.Add(_summaryTipBox);
            contentGrid.Children.Add(p3);
            _panels[3] = p3;
        }

        private bool IsStartupEnabled()
        {
            try
            {
                using (var key = Registry.CurrentUser.OpenSubKey(RunRegKey, false))
                {
                    return key != null && key.GetValue("FrostScreen") != null;
                }
            }
            catch { return false; }
        }

        private void ShowStep(int s)
        {
            _step = s;
            for (int i = 0; i < 4; i++)
            {
                _panels[i].Visibility = (i == s) ? Visibility.Visible : Visibility.Collapsed;
                if (i < s)
                {
                    _stepDots[i].Background = BrushHex("#065F46");
                    _stepNums[i].Text = "✓";
                    _stepNums[i].Foreground = BrushHex("#6EE7B7");
                    _stepLbls[i].Foreground = BrushHex("#A7F3D0");
                    _stepLbls[i].FontWeight = FontWeights.Normal;
                }
                else if (i == s)
                {
                    _stepDots[i].Background = BrushHex("#38BDF8");
                    _stepNums[i].Text = (i + 1).ToString();
                    _stepNums[i].Foreground = BrushHex("#0B0D12");
                    _stepLbls[i].Foreground = Brushes.White;
                    _stepLbls[i].FontWeight = FontWeights.SemiBold;
                }
                else
                {
                    _stepDots[i].Background = BrushHex("#1E2430");
                    _stepNums[i].Text = (i + 1).ToString();
                    _stepNums[i].Foreground = BrushHex("#94A3B8");
                    _stepLbls[i].Foreground = BrushHex("#71717A");
                    _stepLbls[i].FontWeight = FontWeights.Normal;
                }
            }

            bool exists = File.Exists(_exePath);
            if (s == 0)
            {
                _existingBanner.Visibility = exists ? Visibility.Visible : Visibility.Collapsed;
                _btnUninstall.Visibility = exists ? Visibility.Visible : Visibility.Collapsed;
                _btnBack.Visibility = Visibility.Collapsed;
                _btnPrimary.IsEnabled = true;
                _btnPrimary.Content = "Continue";
            }
            else if (s == 1)
            {
                _btnUninstall.Visibility = Visibility.Collapsed;
                _btnBack.Visibility = Visibility.Visible;
                _btnBack.IsEnabled = true;
                _btnBack.Content = "Go Back";
                _btnPrimary.IsEnabled = true;
                _btnPrimary.Content = exists ? "Update & Install" : "Install";
            }
            else if (s == 2)
            {
                _btnUninstall.Visibility = Visibility.Collapsed;
                _btnBack.Visibility = Visibility.Collapsed;
                _btnPrimary.IsEnabled = false;
                _btnPrimary.Content = "Installing...";
                _errorBox.Visibility = Visibility.Collapsed;
            }
            else if (s == 3)
            {
                _btnUninstall.Visibility = Visibility.Collapsed;
                _btnPrimary.IsEnabled = true;
                _btnPrimary.Content = "Close";
                if (_isUninstalling)
                {
                    _btnBack.Visibility = Visibility.Collapsed;
                }
                else
                {
                    _btnBack.Visibility = Visibility.Visible;
                    _btnBack.IsEnabled = true;
                    _btnBack.Content = "Open Settings";
                }
            }
        }

        private void OnPrimaryClicked(object sender, RoutedEventArgs e)
        {
            if (_step == 0) ShowStep(1);
            else if (_step == 1) StartInstallFlow();
            else if (_step == 3) Close();
        }

        private void OnBackClicked(object sender, RoutedEventArgs e)
        {
            if (_step == 1) ShowStep(0);
            else if (_step == 2) ShowStep(1);
            else if (_step == 3 && !_isUninstalling)
            {
                if (File.Exists(_exePath))
                {
                    Process.Start(new ProcessStartInfo(_exePath) { WorkingDirectory = _installDir });
                }
                Close();
            }
        }

        private void StopRunningFrostScreen()
        {
            bool killedAny = false;
            string[] names = new string[] { "FrostScreen", "FrostScreenLive" };
            for (int n = 0; n < names.Length; n++)
            {
                var procs = Process.GetProcessesByName(names[n]);
                for (int i = 0; i < procs.Length; i++)
                {
                    try
                    {
                        procs[i].Kill();
                        procs[i].WaitForExit(2500);
                        killedAny = true;
                    }
                    catch { }
                    finally
                    {
                        try { procs[i].Dispose(); } catch { }
                    }
                }
            }
            if (killedAny)
            {
                Thread.Sleep(300);
            }
        }

        private void WriteSnowflakeIco(string targetIco)
        {
            int sz = 48;
            using (var bmp = new Drawing.Bitmap(sz, sz, Drawing.Imaging.PixelFormat.Format32bppArgb))
            {
                using (var g = Drawing.Graphics.FromImage(bmp))
                {
                    g.Clear(Drawing.Color.Transparent);
                    g.SmoothingMode = Drawing.Drawing2D.SmoothingMode.AntiAlias;
                    using (var bgBrush = new Drawing.SolidBrush(Drawing.Color.FromArgb(255, 17, 24, 39)))
                    using (var borderPen = new Drawing.Pen(Drawing.Color.FromArgb(255, 56, 189, 248), 2.2f))
                    using (var gp = new Drawing.Drawing2D.GraphicsPath())
                    {
                        int d = 14;
                        gp.AddArc(3, 3, d, d, 180, 90);
                        gp.AddArc(sz - 3 - d, 3, d, d, 270, 90);
                        gp.AddArc(sz - 3 - d, sz - 3 - d, d, d, 0, 90);
                        gp.AddArc(3, sz - 3 - d, d, d, 90, 90);
                        gp.CloseFigure();
                        g.FillPath(bgBrush, gp);
                        g.DrawPath(borderPen, gp);
                    }
                    using (var snowPen = new Drawing.Pen(Drawing.Color.FromArgb(255, 224, 242, 254), 2.6f))
                    {
                        snowPen.StartCap = Drawing.Drawing2D.LineCap.Round;
                        snowPen.EndCap = Drawing.Drawing2D.LineCap.Round;
                        double cx = sz * 0.5;
                        double cy = sz * 0.5;
                        double rad = 13.0;
                        for (int i = 0; i < 3; i++)
                        {
                            double a = i * Math.PI / 3.0;
                            float dx = (float)(Math.Cos(a) * rad);
                            float dy = (float)(Math.Sin(a) * rad);
                            g.DrawLine(snowPen, (float)cx - dx, (float)cy - dy, (float)cx + dx, (float)cy + dy);
                        }
                    }
                }

                int andRowBytes = ((sz + 31) / 32) * 4;
                int andBytes = andRowBytes * sz;
                int xorBytes = sz * sz * 4;
                uint imageSize = (uint)(40 + xorBytes + andBytes);

                using (var fs = File.Open(targetIco, FileMode.Create, FileAccess.Write))
                using (var bw = new BinaryWriter(fs))
                {
                    bw.Write((ushort)0); bw.Write((ushort)1); bw.Write((ushort)1);
                    bw.Write((byte)sz); bw.Write((byte)sz); bw.Write((byte)0); bw.Write((byte)0);
                    bw.Write((ushort)1); bw.Write((ushort)32); bw.Write(imageSize); bw.Write((uint)22);
                    bw.Write((uint)40); bw.Write(sz); bw.Write(sz * 2);
                    bw.Write((ushort)1); bw.Write((ushort)32); bw.Write((uint)0);
                    bw.Write((uint)xorBytes); bw.Write(0); bw.Write(0);
                    bw.Write((uint)0); bw.Write((uint)0);
                    for (int y = sz - 1; y >= 0; y--)
                    {
                        for (int x = 0; x < sz; x++)
                        {
                            Drawing.Color c = bmp.GetPixel(x, y);
                            bw.Write(c.B); bw.Write(c.G); bw.Write(c.R); bw.Write(c.A);
                        }
                    }
                    bw.Write(new byte[andBytes]);
                }
            }
        }

        private void CreateShortcut(string lnkPath, string target, string workDir, string iconFile, string desc)
        {
            try
            {
                Type shellType = Type.GetTypeFromProgID("WScript.Shell");
                if (shellType == null) return;
                object shell = Activator.CreateInstance(shellType);
                object sc = shellType.InvokeMember("CreateShortcut", BindingFlags.InvokeMethod, null, shell, new object[] { lnkPath });
                Type scType = sc.GetType();
                scType.InvokeMember("TargetPath", BindingFlags.SetProperty, null, sc, new object[] { target });
                scType.InvokeMember("WorkingDirectory", BindingFlags.SetProperty, null, sc, new object[] { workDir });
                if (!string.IsNullOrEmpty(iconFile) && File.Exists(iconFile))
                {
                    scType.InvokeMember("IconLocation", BindingFlags.SetProperty, null, sc, new object[] { iconFile + ",0" });
                }
                scType.InvokeMember("Description", BindingFlags.SetProperty, null, sc, new object[] { desc });
                scType.InvokeMember("Save", BindingFlags.InvokeMethod, null, sc, null);
            }
            catch { }
        }

        private void ShowInstallError(string msg)
        {
            _txtError.Text = msg;
            _errorBox.Visibility = Visibility.Visible;
            _btnBack.Visibility = Visibility.Visible;
            _btnBack.IsEnabled = true;
            _btnBack.Content = "Go Back";
        }

        private bool EnsureAppSourceFile()
        {
            if (!string.IsNullOrEmpty(_appCsPath) && File.Exists(_appCsPath)) return true;
            if (!string.IsNullOrEmpty(_selfBatPath) && File.Exists(_selfBatPath))
            {
                try
                {
                    string raw = File.ReadAllText(_selfBatPath, Encoding.UTF8);
                    string marker = "//__FROSTSCREEN_" + "APP_START__";
                    int idx = raw.IndexOf(marker, StringComparison.Ordinal);
                    if (idx >= 0)
                    {
                        string appSource = raw.Substring(idx + marker.Length);
                        string fallbackPath = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "FrostScreenApp_" + Guid.NewGuid().ToString("N") + ".cs");
                        File.WriteAllText(fallbackPath, appSource, new UTF8Encoding(true));
                        _appCsPath = fallbackPath;
                        return true;
                    }
                }
                catch { }
            }
            return false;
        }

        private void StartInstallFlow()
        {
            _isUninstalling = false;
            _txtInstallHeading.Text = "Installing FrostScreen...";
            ShowStep(2);

            try
            {
                if (!EnsureAppSourceFile())
                {
                    throw new FileNotFoundException("FrostScreen application source file was not found. Please extract FrostScreen-Windows.zip and run FrostScreen-Setup.bat again.");
                }

                _progressBar.Value = 16;
                _txtProgressStatus.Text = "Stopping any previous FrostScreen instance...";
                StopRunningFrostScreen();

                _progressBar.Value = 30;
                _txtProgressStatus.Text = "Creating program folder & snowflake icon...";
                Directory.CreateDirectory(_installDir);

                bool icoWritten = false;
                for (int attempt = 0; attempt < 4; attempt++)
                {
                    try
                    {
                        WriteSnowflakeIco(_icoPath);
                        icoWritten = true;
                        break;
                    }
                    catch
                    {
                        Thread.Sleep(180);
                    }
                }
                if (!icoWritten && !File.Exists(_icoPath))
                {
                    WriteSnowflakeIco(_icoPath);
                }

                string winDir = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
                string fx64 = System.IO.Path.Combine(System.IO.Path.Combine(System.IO.Path.Combine(winDir, "Microsoft.NET"), "Framework64"), "v4.0.30319");
                string fx32 = System.IO.Path.Combine(System.IO.Path.Combine(System.IO.Path.Combine(winDir, "Microsoft.NET"), "Framework"), "v4.0.30319");
                string fxDir = File.Exists(System.IO.Path.Combine(fx64, "csc.exe")) ? fx64 : (File.Exists(System.IO.Path.Combine(fx32, "csc.exe")) ? fx32 : null);
                if (fxDir == null)
                {
                    throw new Exception(".NET Framework 4.x compiler (csc.exe) was not found.");
                }

                string cscPath = System.IO.Path.Combine(fxDir, "csc.exe");
                string wpfDir = System.IO.Path.Combine(fxDir, "WPF");

                try { if (File.Exists(_stageExePath)) File.Delete(_stageExePath); } catch { }

                var argList = new System.Collections.Generic.List<string>();
                argList.Add("/nologo");
                argList.Add("/target:winexe");
                argList.Add("/codepage:65001");
                argList.Add("/utf8output");
                argList.Add("/optimize+");
                if (File.Exists(_icoPath))
                {
                    argList.Add("/win32icon:\"" + _icoPath + "\"");
                }
                argList.Add("/out:\"" + _stageExePath + "\"");
                argList.Add("/reference:\"" + System.IO.Path.Combine(wpfDir, "PresentationFramework.dll") + "\"");
                argList.Add("/reference:\"" + System.IO.Path.Combine(wpfDir, "PresentationCore.dll") + "\"");
                argList.Add("/reference:\"" + System.IO.Path.Combine(wpfDir, "WindowsBase.dll") + "\"");
                argList.Add("/reference:\"" + System.IO.Path.Combine(fxDir, "System.Xaml.dll") + "\"");
                argList.Add("/reference:\"" + System.IO.Path.Combine(fxDir, "System.Windows.Forms.dll") + "\"");
                argList.Add("/reference:\"" + System.IO.Path.Combine(fxDir, "System.Drawing.dll") + "\"");
                argList.Add("\"" + _appCsPath + "\"");
                string args = string.Join(" ", argList.ToArray());

                _progressBar.Value = 42;
                _animProgress = 42.0;
                _txtProgressStatus.Text = "Building native Windows FrostScreen.exe...";

                lock (_logLock)
                {
                    _cscOutBuf.Length = 0;
                    _cscErrBuf.Length = 0;
                }

                var psi = new ProcessStartInfo(cscPath, args)
                {
                    CreateNoWindow = true,
                    UseShellExecute = false,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    StandardOutputEncoding = Encoding.UTF8,
                    StandardErrorEncoding = Encoding.UTF8
                };
                _compileProc = new Process();
                _compileProc.StartInfo = psi;
                _compileProc.OutputDataReceived += (s, ev) =>
                {
                    if (ev.Data != null)
                    {
                        lock (_logLock) { _cscOutBuf.AppendLine(ev.Data); }
                    }
                };
                _compileProc.ErrorDataReceived += (s, ev) =>
                {
                    if (ev.Data != null)
                    {
                        lock (_logLock) { _cscErrBuf.AppendLine(ev.Data); }
                    }
                };
                _compileProc.Start();
                _compileProc.BeginOutputReadLine();
                _compileProc.BeginErrorReadLine();
                _timer.Start();
            }
            catch (Exception ex)
            {
                ShowInstallError(ex.Message);
            }
        }

        private void OnCompileTimerTick(object sender, EventArgs e)
        {
            if (_compileProc == null) return;
            if (!_compileProc.HasExited)
            {
                if (_animProgress < 78)
                {
                    _animProgress += 1.5;
                    _progressBar.Value = _animProgress;
                }
                return;
            }

            _timer.Stop();
            try { _compileProc.WaitForExit(1500); } catch { }
            int exitCode = _compileProc.ExitCode;
            string outText;
            string errText;
            lock (_logLock)
            {
                outText = _cscOutBuf.ToString();
                errText = _cscErrBuf.ToString();
            }
            _compileProc.Dispose();
            _compileProc = null;

            if (exitCode != 0 || !File.Exists(_stageExePath))
            {
                string combined = (outText + "\n" + errText).Trim();
                ShowInstallError(string.IsNullOrEmpty(combined) ? ("Compiler exited with code " + exitCode) : combined);
                return;
            }

            FinishInstallation();
        }

        private void FinishInstallation()
        {
            try
            {
                _progressBar.Value = 82;
                _txtProgressStatus.Text = "Finalizing FrostScreen.exe...";

                bool promoted = false;
                Exception lastCopyEx = null;
                for (int attempt = 0; attempt < 6; attempt++)
                {
                    try
                    {
                        File.Copy(_stageExePath, _exePath, true);
                        promoted = true;
                        break;
                    }
                    catch (Exception ex)
                    {
                        lastCopyEx = ex;
                        Thread.Sleep(220);
                    }
                }
                try { if (File.Exists(_stageExePath)) File.Delete(_stageExePath); } catch { }
                if (!promoted)
                {
                    throw lastCopyEx ?? new IOException("Could not write FrostScreen.exe to " + _installDir);
                }

                _progressBar.Value = 88;
                _txtProgressStatus.Text = "Creating shortcuts & registering Windows Installed App...";

                string deskDir = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
                string deskLnkPath = !string.IsNullOrEmpty(deskDir) ? System.IO.Path.Combine(deskDir, "FrostScreen.lnk") : "";
                string smRoot = Environment.GetFolderPath(Environment.SpecialFolder.Programs);
                string smDirPath = !string.IsNullOrEmpty(smRoot) ? System.IO.Path.Combine(smRoot, "FrostScreen") : "";

                var uninstList = new System.Collections.Generic.List<string>();
                uninstList.Add("@echo off");
                uninstList.Add("chcp 65001 >nul");
                uninstList.Add("taskkill /F /IM FrostScreen.exe >nul 2>&1");
                uninstList.Add("reg delete \"HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run\" /v FrostScreen /f >nul 2>&1");
                uninstList.Add("reg delete \"HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\FrostScreen\" /f >nul 2>&1");
                if (!string.IsNullOrEmpty(deskLnkPath))
                {
                    uninstList.Add("del /F /Q \"" + deskLnkPath + "\" >nul 2>&1");
                }
                uninstList.Add("del /F /Q \"%UserProfile%\\Desktop\\FrostScreen.lnk\" >nul 2>&1");
                if (!string.IsNullOrEmpty(smDirPath))
                {
                    uninstList.Add("rmdir /S /Q \"" + smDirPath + "\" >nul 2>&1");
                }
                uninstList.Add("rmdir /S /Q \"%AppData%\\Microsoft\\Windows\\Start Menu\\Programs\\FrostScreen\" >nul 2>&1");
                uninstList.Add("start \"\" /b cmd /c ping -n 2 127.0.0.1 ^>nul ^& rmdir /S /Q \"" + _installDir + "\"");
                uninstList.Add("exit /b");
                File.WriteAllLines(_uninstallBatPath, uninstList.ToArray(), new UTF8Encoding(false));

                if (_chkDesktop.IsChecked == true && !string.IsNullOrEmpty(deskLnkPath))
                {
                    CreateShortcut(deskLnkPath, _exePath, _installDir, _icoPath, "FrostScreen Desktop Snow");
                }

                if (_chkStartMenu.IsChecked == true && !string.IsNullOrEmpty(smDirPath))
                {
                    Directory.CreateDirectory(smDirPath);
                    CreateShortcut(System.IO.Path.Combine(smDirPath, "FrostScreen.lnk"), _exePath, _installDir, _icoPath, "FrostScreen Desktop Snow");
                    CreateShortcut(System.IO.Path.Combine(smDirPath, "Uninstall FrostScreen.lnk"), _uninstallBatPath, _installDir, _icoPath, "Uninstall FrostScreen");

                    int sizeKb = 180;
                    try
                    {
                        long len = new FileInfo(_exePath).Length;
                        sizeKb = Math.Max(120, (int)(len / 1024));
                    }
                    catch { }

                    using (var key = Registry.CurrentUser.CreateSubKey(UninstallRegKey))
                    {
                        if (key != null)
                        {
                            key.SetValue("DisplayName", "FrostScreen");
                            key.SetValue("DisplayVersion", "2.0.0");
                            key.SetValue("Publisher", "FrostScreen Studio");
                            key.SetValue("InstallLocation", _installDir);
                            key.SetValue("DisplayIcon", _icoPath);
                            key.SetValue("UninstallString", "cmd.exe /c \"" + _uninstallBatPath + "\"");
                            key.SetValue("EstimatedSize", sizeKb, RegistryValueKind.DWord);
                            key.SetValue("NoModify", 1, RegistryValueKind.DWord);
                            key.SetValue("NoRepair", 1, RegistryValueKind.DWord);
                        }
                    }
                }

                using (var runKey = Registry.CurrentUser.CreateSubKey(RunRegKey))
                {
                    if (runKey != null)
                    {
                        if (_chkStartup.IsChecked == true)
                        {
                            runKey.SetValue("FrostScreen", '"' + _exePath + "\" --tray");
                        }
                        else
                        {
                            runKey.DeleteValue("FrostScreen", false);
                        }
                    }
                }

                _progressBar.Value = 100;
                if (_chkLaunch.IsChecked == true && File.Exists(_exePath))
                {
                    for (int attempt = 0; attempt < 3; attempt++)
                    {
                        try
                        {
                            Process.Start(new ProcessStartInfo(_exePath, "--tray") { WorkingDirectory = _installDir });
                            break;
                        }
                        catch
                        {
                            if (attempt == 2) throw;
                            Thread.Sleep(250);
                        }
                    }
                }

                _txtDoneTitle.Text = "The installation was successful.";
                _txtDoneSub.Text = "FrostScreen is installed and active on your desktop.";
                _summaryTipBox.Visibility = Visibility.Visible;
                ShowStep(3);
            }
            catch (Exception ex)
            {
                ShowInstallError(ex.Message);
            }
        }

        private void StartUninstallFlow()
        {
            _isUninstalling = true;
            _txtInstallHeading.Text = "Uninstalling FrostScreen...";
            ShowStep(2);

            try
            {
                _progressBar.Value = 25;
                _txtProgressStatus.Text = "Stopping FrostScreen...";
                StopRunningFrostScreen();

                _progressBar.Value = 55;
                _txtProgressStatus.Text = "Removing shortcuts & Windows Installed Apps entry...";
                try { Registry.CurrentUser.DeleteSubKeyTree(UninstallRegKey, false); } catch { }
                try
                {
                    using (var rk = Registry.CurrentUser.OpenSubKey(RunRegKey, true))
                    {
                        if (rk != null) rk.DeleteValue("FrostScreen", false);
                    }
                }
                catch { }

                string deskDir = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
                if (!string.IsNullOrEmpty(deskDir))
                {
                    string deskLnk = System.IO.Path.Combine(deskDir, "FrostScreen.lnk");
                    if (File.Exists(deskLnk)) File.Delete(deskLnk);
                }

                string smRoot = Environment.GetFolderPath(Environment.SpecialFolder.Programs);
                if (!string.IsNullOrEmpty(smRoot))
                {
                    string smDir = System.IO.Path.Combine(smRoot, "FrostScreen");
                    if (Directory.Exists(smDir)) Directory.Delete(smDir, true);
                }

                _progressBar.Value = 85;
                _txtProgressStatus.Text = "Cleaning up program files...";
                if (Directory.Exists(_installDir))
                {
                    bool deleted = false;
                    for (int attempt = 0; attempt < 5; attempt++)
                    {
                        try
                        {
                            Directory.Delete(_installDir, true);
                            deleted = true;
                            break;
                        }
                        catch
                        {
                            Thread.Sleep(200);
                        }
                    }
                    if (!deleted && Directory.Exists(_installDir))
                    {
                        try
                        {
                            Process.Start(new ProcessStartInfo("cmd.exe", "/c ping -n 2 127.0.0.1 >nul & rmdir /S /Q \"" + _installDir + "\"")
                            {
                                CreateNoWindow = true,
                                UseShellExecute = false
                            });
                        }
                        catch { }
                    }
                }

                _progressBar.Value = 100;
                _txtDoneTitle.Text = "FrostScreen was uninstalled.";
                _txtDoneSub.Text = "All FrostScreen files and shortcuts have been removed.";
                _summaryTipBox.Visibility = Visibility.Collapsed;
                ShowStep(3);
            }
            catch (Exception ex)
            {
                ShowInstallError(ex.Message);
            }
        }
    }

    public static class Program
    {
        [STAThread]
        public static void Main(string[] args)
        {
            try
            {
                string appCs = (args != null && args.Length > 0) ? args[0] : "";
                string selfBat = (args != null && args.Length > 1) ? args[1] : "";
                var app = new Application();
                app.Run(new SetupWindow(appCs, selfBat));
            }
            catch (Exception ex)
            {
                MessageBox.Show(ex.ToString(), "FrostScreen Setup Error", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }
    }
}
//__FROSTSCREEN_APP_START__
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;
using Forms = System.Windows.Forms;
using Drawing = System.Drawing;

namespace FrostScreenApp
{
    public class SnowFlake
    {
        public double X;
        public double Y;
        public double Z;
        public double Radius;
        public double Phase;
        public double DriftFreq;
        public double Angle;
        public double Spin;
        public double Opacity;
        public double Vx;
        public double Vy;
        public int Shape;
        public int ColorIndex;
        public bool IsAvalanche;
    }

    public class SweptPuff
    {
        public double X;
        public double Y;
        public double Vx;
        public double Vy;
        public double Radius;
        public double Life;
        public double MaxLife;
        public int ColorIndex;
    }

    public class WindowDriftSurface
    {
        public IntPtr Hwnd;
        public double Left;
        public double Top;
        public double Width;
        public double Height;
        public double[] Buckets;
        public bool Seen;
    }

    public class PenguinJob
    {
        public bool IsTaskbar;
        public IntPtr WindowHwnd;
        public double StartX;
        public double EndX;
        public double Y;
        public int Dir;
    }

    public class PenguinAgent
    {
        public bool Active;
        public bool UseShovel;
        public Brush ScarfBrush;
        public double X;
        public double Y;
        public int Dir;
        public double Cycle;
        public int Phase; // 0=Waiting, 1=Walking, 2=Hopping, 3=Waving, 4=Leaving
        public double WaitTimer;
        public List<PenguinJob> Jobs = new List<PenguinJob>();
        public PenguinJob CurrentJob;
        public double HopProgress;
        public double HopStartX;
        public double HopStartY;
        public double HopEndX;
        public double HopEndY;
        public double WaveTime;
        public double JumpY;
        public double JumpVy;
    }

    public class SnowCanvasElement : FrameworkElement
    {
        private readonly List<SnowFlake> _flakes = new List<SnowFlake>();
        private readonly List<SweptPuff> _puffs = new List<SweptPuff>();
        private readonly List<WindowDriftSurface> _orderedWindows = new List<WindowDriftSurface>();
        private readonly Dictionary<IntPtr, WindowDriftSurface> _windowDrifts = new Dictionary<IntPtr, WindowDriftSurface>();
        private readonly List<PenguinAgent> _penguins = new List<PenguinAgent>();
        private readonly Random _rng = new Random();
        private double[] _taskbarDrift;
        private const int BucketWidth = 4;

        public int FlakeCount = 680;
        public double FallSpeed = 2.90;
        public double WindSpeed = 7.50;
        public double Turbulence = 0.85;
        public double BaseSize = 6.0;
        public int FlakeShape = 0; // 0=Circle, 1=Star, 2=Geometric, 3=Crystal, 4=Pixel, 5=Bokeh
        public bool MixedShapes = false;
        public int[] EnabledShapes = new int[] { 0, 1, 2, 3 };
        public bool AccumulateOnTaskbar = true;
        public bool AccumulateOnWindows = true;
        public bool CursorWake = true;
        public bool SnowEnabled = true;
        public bool IsAutumn = false;
        public bool IsPaused = false;
        public bool IsBlizzard = false;
        public bool PenguinDuo = true;
        public bool ShowSnowman = true;
        public int PenguinTimerMinutes = 0;
        public IntPtr OverlayHwnd = IntPtr.Zero;
        public IntPtr SettingsHwnd = IntPtr.Zero;
        private double _penguinTimerSeconds = 0;
        private double _winScanTimer = 0.2;
        private double _snowmanJumpY = 0;
        private double _snowmanJumpVy = 0;
        private bool _wasLeftDown = false;

        // Cartoon Brushes & Pens
        private readonly SolidColorBrush _penguinBodyBrush;
        private readonly SolidColorBrush _penguinBellyBrush;
        private readonly SolidColorBrush _penguinBeakBrush;
        private readonly SolidColorBrush _penguinScarfBlueBrush;
        private readonly SolidColorBrush _penguinScarfCoralBrush;
        private readonly SolidColorBrush _autumnScarfBrush;
        private readonly SolidColorBrush _autumnHatBandBrush;
        private readonly SolidColorBrush _cheekBrush;
        private readonly Pen _broomStickPen;
        private readonly SolidColorBrush _broomBrush;
        private readonly Pen _broomBandPen;
        private readonly Pen _shovelHandlePen;
        private readonly SolidColorBrush _shovelBladeBrush;
        private readonly Pen _shovelGripPen;
        private readonly SolidColorBrush _snowmanBodyBrush;
        private readonly Pen _snowmanOutlinePen;
        private readonly SolidColorBrush _hatBrush;
        private readonly Pen _twigPen;
        private readonly SolidColorBrush _shadowBrush;

        private readonly double _screenWidth;
        private readonly double _screenHeight;
        private readonly double _taskbarTop;
        private readonly SolidColorBrush[] _alphaBrushes;
        private readonly Pen[] _crystalPens;
        private readonly Pen[] _unitGeoPens;
        private readonly SolidColorBrush[][] _autumnBrushes;
        private readonly Pen _autumnStemPen;
        private readonly LinearGradientBrush _autumnDriftBrush;
        private readonly StreamGeometry _starUnitGeo;
        private readonly StreamGeometry _hexUnitGeo;
        private readonly StreamGeometry _triUnitGeo;
        private readonly StreamGeometry _birchLeafGeo;
        private readonly StreamGeometry _mapleLeafGeo;
        private readonly StreamGeometry _ginkgoLeafGeo;
        private readonly StreamGeometry _oakLeafGeo;
        private Drawing.Point _lastMouse;
        private bool _hasMouse = false;
        private double _time = 0;

        [StructLayout(LayoutKind.Sequential)]
        private struct RECT
        {
            public int Left;
            public int Top;
            public int Right;
            public int Bottom;
        }

        private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

        [DllImport("user32.dll")]
        private static extern bool GetCursorPos(out Drawing.Point lpPoint);

        [DllImport("user32.dll")]
        private static extern short GetAsyncKeyState(int vKey);

        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern bool IsIconic(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);

        [DllImport("user32.dll")]
        private static extern int GetWindowTextLength(IntPtr hWnd);

        [DllImport("dwmapi.dll")]
        private static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out RECT pvAttribute, int cbAttribute);

        [DllImport("dwmapi.dll")]
        private static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out int pvAttribute, int cbAttribute);

        public SnowCanvasElement(double screenWidth, double screenHeight, double taskbarTop)
        {
            _screenWidth = screenWidth;
            _screenHeight = screenHeight;
            _taskbarTop = taskbarTop;
            IsHitTestVisible = false;

            int buckets = Math.Max(1, (int)Math.Ceiling(screenWidth / BucketWidth));
            _taskbarDrift = new double[buckets];

            _alphaBrushes = new SolidColorBrush[11];
            _crystalPens = new Pen[11];
            _unitGeoPens = new Pen[11];
            for (int i = 0; i <= 10; i++)
            {
                byte a = (byte)Math.Min(255, Math.Max(20, i * 24));
                var b = new SolidColorBrush(Color.FromArgb(a, 240, 248, 255));
                b.Freeze();
                _alphaBrushes[i] = b;

                var p = new Pen(b, 1.15);
                p.Freeze();
                _crystalPens[i] = p;

                var up = new Pen(b, 0.22);
                up.Freeze();
                _unitGeoPens[i] = up;
            }

            byte[][] autumnRgb = new byte[][]
            {
                new byte[] { 249, 115, 22 },
                new byte[] { 251, 146, 60 },
                new byte[] { 245, 158, 11 },
                new byte[] { 250, 204, 21 },
                new byte[] { 234, 88, 12 }
            };
            _autumnBrushes = new SolidColorBrush[autumnRgb.Length][];
            for (int c = 0; c < autumnRgb.Length; c++)
            {
                _autumnBrushes[c] = new SolidColorBrush[11];
                for (int i = 0; i <= 10; i++)
                {
                    byte a = (byte)Math.Min(255, Math.Max(24, i * 24));
                    var ab = new SolidColorBrush(Color.FromArgb(a, autumnRgb[c][0], autumnRgb[c][1], autumnRgb[c][2]));
                    ab.Freeze();
                    _autumnBrushes[c][i] = ab;
                }
            }

            _autumnStemPen = new Pen(new SolidColorBrush(Color.FromArgb(165, 120, 53, 15)), 0.12);
            _autumnStemPen.StartLineCap = PenLineCap.Round;
            _autumnStemPen.EndLineCap = PenLineCap.Round;
            _autumnStemPen.Freeze();

            _autumnDriftBrush = new LinearGradientBrush(
                Color.FromArgb(240, 251, 191, 36),
                Color.FromArgb(228, 234, 88, 12),
                new Point(0, 0),
                new Point(0, 1));
            _autumnDriftBrush.Freeze();

            _starUnitGeo = new StreamGeometry();
            using (var ctx = _starUnitGeo.Open())
            {
                for (int i = 0; i < 12; i++)
                {
                    double rad = (i % 2 == 0) ? 1.38 : 0.54;
                    double a = i * Math.PI / 6.0;
                    var pt = new Point(Math.Cos(a) * rad, Math.Sin(a) * rad);
                    if (i == 0) ctx.BeginFigure(pt, true, true);
                    else ctx.LineTo(pt, true, false);
                }
            }
            _starUnitGeo.Freeze();

            _hexUnitGeo = new StreamGeometry();
            using (var ctx = _hexUnitGeo.Open())
            {
                for (int i = 0; i < 6; i++)
                {
                    double a = i * Math.PI / 3.0;
                    var pt = new Point(Math.Cos(a) * 1.32, Math.Sin(a) * 1.32);
                    if (i == 0) ctx.BeginFigure(pt, false, true);
                    else ctx.LineTo(pt, true, false);
                }
            }
            _hexUnitGeo.Freeze();

            _triUnitGeo = new StreamGeometry();
            using (var ctx = _triUnitGeo.Open())
            {
                for (int i = 0; i < 3; i++)
                {
                    double a = i * 2.0 * Math.PI / 3.0;
                    var pt = new Point(Math.Cos(a) * 0.62, Math.Sin(a) * 0.62);
                    if (i == 0) ctx.BeginFigure(pt, true, true);
                    else ctx.LineTo(pt, true, false);
                }
            }
            _triUnitGeo.Freeze();

            _birchLeafGeo = new StreamGeometry();
            using (var ctx = _birchLeafGeo.Open())
            {
                ctx.BeginFigure(new Point(0, -1.0), true, true);
                ctx.QuadraticBezierTo(new Point(0.92, -0.25), new Point(0, 0.95), true, false);
                ctx.QuadraticBezierTo(new Point(-0.92, -0.25), new Point(0, -1.0), true, false);
            }
            _birchLeafGeo.Freeze();

            _mapleLeafGeo = new StreamGeometry();
            using (var ctx = _mapleLeafGeo.Open())
            {
                ctx.BeginFigure(new Point(0, -1.0), true, true);
                ctx.LineTo(new Point(0.26, -0.42), true, false);
                ctx.LineTo(new Point(0.88, -0.46), true, false);
                ctx.LineTo(new Point(0.48, 0.04), true, false);
                ctx.LineTo(new Point(0.74, 0.55), true, false);
                ctx.LineTo(new Point(0.18, 0.34), true, false);
                ctx.LineTo(new Point(0, 0.70), true, false);
                ctx.LineTo(new Point(-0.18, 0.34), true, false);
                ctx.LineTo(new Point(-0.74, 0.55), true, false);
                ctx.LineTo(new Point(-0.48, 0.04), true, false);
                ctx.LineTo(new Point(-0.88, -0.46), true, false);
                ctx.LineTo(new Point(-0.26, -0.42), true, false);
            }
            _mapleLeafGeo.Freeze();

            _ginkgoLeafGeo = new StreamGeometry();
            using (var ctx = _ginkgoLeafGeo.Open())
            {
                ctx.BeginFigure(new Point(0, 0.72), true, true);
                ctx.LineTo(new Point(-0.92, -0.38), true, false);
                ctx.QuadraticBezierTo(new Point(-0.42, -0.98), new Point(-0.05, -0.62), true, false);
                ctx.LineTo(new Point(0, -0.38), true, false);
                ctx.LineTo(new Point(0.05, -0.62), true, false);
                ctx.QuadraticBezierTo(new Point(0.42, -0.98), new Point(0.92, -0.38), true, false);
            }
            _ginkgoLeafGeo.Freeze();

            _oakLeafGeo = new StreamGeometry();
            using (var ctx = _oakLeafGeo.Open())
            {
                ctx.BeginFigure(new Point(0, -1.0), true, true);
                ctx.QuadraticBezierTo(new Point(0.46, -0.72), new Point(0.32, -0.42), true, false);
                ctx.QuadraticBezierTo(new Point(0.85, -0.25), new Point(0.44, 0.06), true, false);
                ctx.QuadraticBezierTo(new Point(0.72, 0.42), new Point(0.24, 0.56), true, false);
                ctx.LineTo(new Point(0, 0.80), true, false);
                ctx.LineTo(new Point(-0.24, 0.56), true, false);
                ctx.QuadraticBezierTo(new Point(-0.72, 0.42), new Point(-0.44, 0.06), true, false);
                ctx.QuadraticBezierTo(new Point(-0.85, -0.25), new Point(-0.32, -0.42), true, false);
                ctx.QuadraticBezierTo(new Point(-0.46, -0.72), new Point(0, -1.0), true, false);
            }
            _oakLeafGeo.Freeze();

            _penguinBodyBrush = new SolidColorBrush(Color.FromRgb(30, 41, 59));
            _penguinBodyBrush.Freeze();
            _penguinBellyBrush = new SolidColorBrush(Color.FromRgb(248, 250, 252));
            _penguinBellyBrush.Freeze();
            _penguinBeakBrush = new SolidColorBrush(Color.FromRgb(249, 115, 22));
            _penguinBeakBrush.Freeze();
            _penguinScarfBlueBrush = new SolidColorBrush(Color.FromRgb(56, 189, 248));
            _penguinScarfBlueBrush.Freeze();
            _penguinScarfCoralBrush = new SolidColorBrush(Color.FromRgb(251, 113, 133));
            _penguinScarfCoralBrush.Freeze();
            _autumnScarfBrush = new SolidColorBrush(Color.FromRgb(245, 158, 11));
            _autumnScarfBrush.Freeze();
            _autumnHatBandBrush = new SolidColorBrush(Color.FromRgb(234, 88, 12));
            _autumnHatBandBrush.Freeze();
            _cheekBrush = new SolidColorBrush(Color.FromArgb(140, 251, 113, 133));
            _cheekBrush.Freeze();

            _broomStickPen = new Pen(new SolidColorBrush(Color.FromRgb(180, 83, 9)), 2.5);
            _broomStickPen.Freeze();
            _broomBrush = new SolidColorBrush(Color.FromRgb(251, 191, 36));
            _broomBrush.Freeze();
            _broomBandPen = new Pen(new SolidColorBrush(Color.FromRgb(239, 68, 68)), 2.2);
            _broomBandPen.Freeze();

            _shovelHandlePen = new Pen(new SolidColorBrush(Color.FromRgb(146, 64, 14)), 2.5);
            _shovelHandlePen.Freeze();
            _shovelBladeBrush = new SolidColorBrush(Color.FromRgb(56, 189, 248));
            _shovelBladeBrush.Freeze();
            _shovelGripPen = new Pen(_shovelBladeBrush, 2.0);
            _shovelGripPen.Freeze();

            _snowmanBodyBrush = new SolidColorBrush(Color.FromRgb(248, 250, 252));
            _snowmanBodyBrush.Freeze();
            _snowmanOutlinePen = new Pen(new SolidColorBrush(Color.FromArgb(95, 148, 163, 184)), 1.0);
            _snowmanOutlinePen.Freeze();
            _hatBrush = new SolidColorBrush(Color.FromRgb(30, 41, 59));
            _hatBrush.Freeze();
            _twigPen = new Pen(new SolidColorBrush(Color.FromRgb(120, 53, 15)), 2.0);
            _twigPen.Freeze();
            _shadowBrush = new SolidColorBrush(Color.FromArgb(65, 2, 6, 23));
            _shadowBrush.Freeze();

            InitFlakes();
        }

        private int PickShape()
        {
            if (MixedShapes && EnabledShapes != null && EnabledShapes.Length > 0)
            {
                return EnabledShapes[_rng.Next(EnabledShapes.Length)];
            }
            return FlakeShape;
        }

        private void InitFlakes()
        {
            _flakes.Clear();
            if (!SnowEnabled) return;
            for (int i = 0; i < FlakeCount; i++)
            {
                _flakes.Add(SpawnFlake(true));
            }
        }

        public void RefreshExistingShapes()
        {
            for (int i = 0; i < _flakes.Count; i++)
            {
                _flakes[i].Shape = PickShape();
                _flakes[i].Opacity = _flakes[i].Shape == 5 ? 0.2 + _flakes[i].Z * 0.35 : Math.Min(0.95, 0.35 + _flakes[i].Z * 0.55);
            }
        }

        public void SetPenguinTimer(int minutes)
        {
            PenguinTimerMinutes = minutes;
            _penguinTimerSeconds = minutes * 60.0;
        }

        private SnowFlake SpawnFlake(bool randomY)
        {
            double z = 0.35 + _rng.NextDouble() * 0.75;
            int shape = PickShape();
            double radius = Math.Max(1.4, (BaseSize * 0.5) * z * (0.7 + _rng.NextDouble() * 0.6));
            if (shape == 5) radius *= 1.55;
            return new SnowFlake
            {
                X = _rng.NextDouble() * _screenWidth,
                Y = randomY ? _rng.NextDouble() * _screenHeight : -radius * 3,
                Z = z,
                Radius = radius,
                Phase = _rng.NextDouble() * Math.PI * 2,
                DriftFreq = 0.7 + _rng.NextDouble() * 1.4,
                Angle = _rng.NextDouble() * Math.PI * 2,
                Spin = (_rng.NextDouble() - 0.5) * 1.8,
                Opacity = shape == 5 ? 0.2 + z * 0.35 : Math.Min(0.95, 0.35 + z * 0.55),
                Vx = 0,
                Vy = 0,
                Shape = shape,
                ColorIndex = _rng.Next(5)
            };
        }

        public void RandomizeAllShapes()
        {
            MixedShapes = true;
            if (EnabledShapes == null || EnabledShapes.Length < 2)
            {
                EnabledShapes = new int[] { 0, 1, 2, 3 };
            }
            RefreshExistingShapes();
            InvalidateVisual();
        }

        private void RefreshOpenWindows(double dpiX, double dpiY)
        {
            _orderedWindows.Clear();
            foreach (var kvp in _windowDrifts)
            {
                kvp.Value.Seen = false;
            }

            if (!AccumulateOnWindows)
            {
                _windowDrifts.Clear();
                return;
            }

            double vLeft = SystemParameters.VirtualScreenLeft;
            double vTop = SystemParameters.VirtualScreenTop;
            var sb = new StringBuilder(128);

            EnumWindows(delegate(IntPtr hwnd, IntPtr lParam)
            {
                if (hwnd == OverlayHwnd || hwnd == SettingsHwnd) return true;
                if (!IsWindowVisible(hwnd) || IsIconic(hwnd)) return true;
                if (GetWindowTextLength(hwnd) == 0) return true;

                try
                {
                    int cloaked = 0;
                    if (DwmGetWindowAttribute(hwnd, 14, out cloaked, 4) == 0 && cloaked != 0)
                    {
                        return true;
                    }
                }
                catch { }

                sb.Clear();
                GetClassName(hwnd, sb, sb.Capacity);
                string cls = sb.ToString();
                if (cls == "Shell_TrayWnd" || cls == "Shell_SecondaryTrayWnd" || cls == "Progman" || cls == "WorkerW" || cls == "Windows.UI.Core.CoreWindow" || cls == "Button")
                {
                    return true;
                }

                RECT rect;
                bool gotBounds = false;
                try
                {
                    if (DwmGetWindowAttribute(hwnd, 9, out rect, Marshal.SizeOf(typeof(RECT))) == 0)
                    {
                        gotBounds = true;
                    }
                }
                catch { }

                if (!gotBounds && !GetWindowRect(hwnd, out rect)) return true;

                double left = rect.Left * dpiX - vLeft;
                double top = rect.Top * dpiY - vTop;
                double width = (rect.Right - rect.Left) * dpiX;
                double height = (rect.Bottom - rect.Top) * dpiY;

                if (width < 90 || height < 48) return true;
                if (top <= 4 || top >= _taskbarTop - 16) return true;
                if (width >= _screenWidth * 0.96 && height >= _taskbarTop * 0.94) return true;

                int targetBuckets = Math.Max(1, (int)Math.Ceiling(width / BucketWidth));
                WindowDriftSurface surf;
                if (!_windowDrifts.TryGetValue(hwnd, out surf))
                {
                    surf = new WindowDriftSurface
                    {
                        Hwnd = hwnd,
                        Left = left,
                        Top = top,
                        Width = width,
                        Height = height,
                        Buckets = new double[targetBuckets],
                        Seen = true
                    };
                    _windowDrifts[hwnd] = surf;
                }
                else
                {
                    if (surf.Buckets.Length != targetBuckets)
                    {
                        var resized = new double[targetBuckets];
                        Array.Copy(surf.Buckets, resized, Math.Min(surf.Buckets.Length, targetBuckets));
                        surf.Buckets = resized;
                    }

                    double moveDist = Math.Sqrt((left - surf.Left) * (left - surf.Left) + (top - surf.Top) * (top - surf.Top));
                    if (moveDist > 8.0)
                    {
                        double shedRatio = Math.Min(0.65, moveDist / 55.0);
                        for (int b = 0; b < surf.Buckets.Length; b += 2)
                        {
                            double h = surf.Buckets[b];
                            if (h > 1.5 && _rng.NextDouble() < shedRatio)
                            {
                                _flakes.Add(new SnowFlake
                                {
                                    X = left + b * BucketWidth,
                                    Y = top - h * 0.3,
                                    Z = 0.75,
                                    Radius = 1.8 + _rng.NextDouble() * 1.8,
                                    Phase = _rng.NextDouble() * Math.PI * 2,
                                    DriftFreq = 1.2,
                                    Angle = 0,
                                    Spin = (_rng.NextDouble() - 0.5) * 2.0,
                                    Opacity = 0.88,
                                    Vx = (left - surf.Left) * 1.5 + (_rng.NextDouble() - 0.5) * 40.0,
                                    Vy = 25.0 + _rng.NextDouble() * 45.0,
                                    Shape = PickShape(),
                                    ColorIndex = _rng.Next(5),
                                    IsAvalanche = true
                                });
                                surf.Buckets[b] *= 0.35;
                            }
                        }
                    }

                    surf.Left = left;
                    surf.Top = top;
                    surf.Width = width;
                    surf.Height = height;
                    surf.Seen = true;
                }

                _orderedWindows.Add(surf);
                return true;
            }, IntPtr.Zero);

            var stale = new List<IntPtr>();
            foreach (var kvp in _windowDrifts)
            {
                if (!kvp.Value.Seen) stale.Add(kvp.Key);
            }
            for (int i = 0; i < stale.Count; i++)
            {
                _windowDrifts.Remove(stale[i]);
            }
        }

        private List<PenguinJob> CloneJobs(List<PenguinJob> source)
        {
            var list = new List<PenguinJob>();
            for (int i = 0; i < source.Count; i++)
            {
                var j = source[i];
                list.Add(new PenguinJob
                {
                    IsTaskbar = j.IsTaskbar,
                    WindowHwnd = j.WindowHwnd,
                    StartX = j.StartX,
                    EndX = j.EndX,
                    Y = j.Y,
                    Dir = j.Dir
                });
            }
            return list;
        }

        private PenguinAgent BuildPenguinAgent(bool useShovel, Brush scarfBrush, double waitTimer, List<PenguinJob> jobs)
        {
            var cloned = CloneJobs(jobs);
            var firstJob = cloned[0];
            cloned.RemoveAt(0);
            return new PenguinAgent
            {
                Active = true,
                UseShovel = useShovel,
                ScarfBrush = scarfBrush,
                X = -28,
                Y = firstJob.IsTaskbar ? firstJob.Y : _taskbarTop,
                Dir = 1,
                Cycle = useShovel ? 1.4 : 0,
                Phase = waitTimer > 0 ? 0 : (firstJob.IsTaskbar ? 1 : 2),
                WaitTimer = waitTimer,
                Jobs = cloned,
                CurrentJob = firstJob,
                HopProgress = 0,
                HopStartX = -20,
                HopStartY = firstJob.Y - 24,
                HopEndX = firstJob.StartX,
                HopEndY = firstJob.Y,
                WaveTime = 0,
                JumpY = 0,
                JumpVy = 0
            };
        }

        private void SweepDriftAtPoint(double cx, double cy, double radiusPx, int dirX)
        {
            if (Math.Abs(cy - _taskbarTop) <= 36)
            {
                int startB = Math.Max(0, (int)Math.Floor((cx - radiusPx) / BucketWidth));
                int endB = Math.Min(_taskbarDrift.Length - 1, (int)Math.Ceiling((cx + radiusPx) / BucketWidth));
                for (int b = startB; b <= endB; b++)
                {
                    double h = _taskbarDrift[b];
                    if (h > 0.3)
                    {
                        if (_rng.NextDouble() < 0.35)
                        {
                            _puffs.Add(new SweptPuff
                            {
                                X = b * BucketWidth,
                                Y = _taskbarTop - Math.Min(h, 8),
                                Vx = dirX * (25 + _rng.NextDouble() * 55) + (_rng.NextDouble() - 0.5) * 40,
                                Vy = -28 - _rng.NextDouble() * 45,
                                Radius = 1.8 + _rng.NextDouble() * 2.2,
                                Life = 0,
                                MaxLife = 0.45 + _rng.NextDouble() * 0.35,
                                ColorIndex = _rng.Next(5)
                            });
                        }
                        _taskbarDrift[b] = 0;
                    }
                }
            }

            foreach (var surf in _windowDrifts.Values)
            {
                if (Math.Abs(cy - surf.Top) > 36) continue;
                int startB = Math.Max(0, (int)Math.Floor((cx - radiusPx - surf.Left) / BucketWidth));
                int endB = Math.Min(surf.Buckets.Length - 1, (int)Math.Ceiling((cx + radiusPx - surf.Left) / BucketWidth));
                for (int b = startB; b <= endB; b++)
                {
                    double h = surf.Buckets[b];
                    if (h > 0.3)
                    {
                        if (_rng.NextDouble() < 0.35)
                        {
                            _puffs.Add(new SweptPuff
                            {
                                X = surf.Left + b * BucketWidth,
                                Y = surf.Top - Math.Min(h, 8),
                                Vx = dirX * (25 + _rng.NextDouble() * 55) + (_rng.NextDouble() - 0.5) * 40,
                                Vy = -28 - _rng.NextDouble() * 45,
                                Radius = 1.8 + _rng.NextDouble() * 2.2,
                                Life = 0,
                                MaxLife = 0.45 + _rng.NextDouble() * 0.35,
                                ColorIndex = _rng.Next(5)
                            });
                        }
                        surf.Buckets[b] = 0;
                    }
                }
            }
        }

        public void SweepWithPenguin()
        {
            var jobs = new List<PenguinJob>();
            double maxSnowPx = 0;

            var sortedWins = new List<WindowDriftSurface>(_orderedWindows);
            sortedWins.Sort(delegate(WindowDriftSurface a, WindowDriftSurface b) { return a.Top.CompareTo(b.Top); });

            for (int w = 0; w < sortedWins.Count; w++)
            {
                var win = sortedWins[w];
                bool hasSnow = false;
                for (int b = 0; b < win.Buckets.Length; b++)
                {
                    if (win.Buckets[b] > maxSnowPx) maxSnowPx = win.Buckets[b];
                    if (win.Buckets[b] > 0.6) hasSnow = true;
                }
                if (hasSnow && win.Top > 32)
                {
                    jobs.Add(new PenguinJob
                    {
                        IsTaskbar = false,
                        WindowHwnd = win.Hwnd,
                        StartX = win.Left + 12,
                        EndX = win.Left + win.Width - 12,
                        Y = win.Top,
                        Dir = 1
                    });
                }
            }

            for (int b = 0; b < _taskbarDrift.Length; b++)
            {
                if (_taskbarDrift[b] > maxSnowPx) maxSnowPx = _taskbarDrift[b];
            }

            jobs.Add(new PenguinJob
            {
                IsTaskbar = true,
                WindowHwnd = IntPtr.Zero,
                StartX = 24,
                EndX = Math.Max(120, _screenWidth - 24),
                Y = _taskbarTop,
                Dir = 1
            });

            _penguins.Clear();
            Brush primaryScarf = IsAutumn ? (Brush)_autumnScarfBrush : _penguinScarfBlueBrush;
            Brush secondaryScarf = IsAutumn ? (Brush)_autumnHatBandBrush : _penguinScarfCoralBrush;
            _penguins.Add(BuildPenguinAgent(false, primaryScarf, 0, jobs));
            if (PenguinDuo || maxSnowPx >= 11.0)
            {
                _penguins.Add(BuildPenguinAgent(true, secondaryScarf, 0.65, jobs));
            }

            if (PenguinTimerMinutes > 0)
            {
                _penguinTimerSeconds = PenguinTimerMinutes * 60.0;
            }
        }

        public void ClearAccumulation()
        {
            Array.Clear(_taskbarDrift, 0, _taskbarDrift.Length);
            foreach (var surf in _windowDrifts.Values)
            {
                Array.Clear(surf.Buckets, 0, surf.Buckets.Length);
            }
            InvalidateVisual();
        }

        public void Step(double dt)
        {
            if (IsPaused) return;
            _time += dt;

            if (PenguinTimerMinutes > 0 && _penguins.Count == 0)
            {
                _penguinTimerSeconds -= dt;
                if (_penguinTimerSeconds <= 0)
                {
                    SweepWithPenguin();
                }
            }

            var source = PresentationSource.FromVisual(this);
            double dpiX = source != null && source.CompositionTarget != null ? source.CompositionTarget.TransformFromDevice.M11 : 1.0;
            double dpiY = source != null && source.CompositionTarget != null ? source.CompositionTarget.TransformFromDevice.M22 : 1.0;

            _winScanTimer -= dt;
            if (_winScanTimer <= 0)
            {
                _winScanTimer = 0.15;
                RefreshOpenWindows(dpiX, dpiY);
            }

            Drawing.Point cursor;
            double mouseVx = 0;
            double mouseVy = 0;
            bool hasCursorPos = GetCursorPos(out cursor);
            bool cursorOk = CursorWake && hasCursorPos;
            double cursorX = 0;
            double cursorY = 0;
            if (hasCursorPos)
            {
                cursorX = cursor.X * dpiX - SystemParameters.VirtualScreenLeft;
                cursorY = cursor.Y * dpiY - SystemParameters.VirtualScreenTop;
                if (_hasMouse)
                {
                    mouseVx = (cursorX - _lastMouse.X) * 0.45;
                    mouseVy = (cursorY - _lastMouse.Y) * 0.45;
                }
                _lastMouse = new Drawing.Point((int)cursorX, (int)cursorY);
                _hasMouse = true;
            }

            // Detect real desktop left-click edge to trigger Penguin/Snowman joyful jump
            bool leftDown = (GetAsyncKeyState(0x01) & 0x8000) != 0;
            double snowmanX = Math.Max(120, _screenWidth * 0.78);
            if (leftDown && !_wasLeftDown && hasCursorPos)
            {
                for (int i = 0; i < _penguins.Count; i++)
                {
                    var p = _penguins[i];
                    if (!p.Active || p.Phase == 0) continue;
                    double dx = cursorX - p.X;
                    double dy = cursorY - (p.Y - 20 - p.JumpY);
                    if (Math.Sqrt(dx * dx + dy * dy) <= 38.0)
                    {
                        p.JumpVy = 235.0;
                        for (int s = 0; s < 8; s++)
                        {
                            double a = (s / 8.0) * Math.PI * 2.0;
                            _puffs.Add(new SweptPuff
                            {
                                X = p.X,
                                Y = p.Y - 22 - p.JumpY,
                                Vx = Math.Cos(a) * (45 + _rng.NextDouble() * 40),
                                Vy = Math.Sin(a) * (45 + _rng.NextDouble() * 40) - 35,
                                Radius = 2.0 + _rng.NextDouble() * 1.8,
                                Life = 0,
                                MaxLife = 0.55
                            });
                        }
                        break;
                    }
                }

                if (ShowSnowman)
                {
                    double sdx = cursorX - snowmanX;
                    double sdy = cursorY - (_taskbarTop - 26);
                    if (Math.Sqrt(sdx * sdx + sdy * sdy) <= 34.0)
                    {
                        _snowmanJumpVy = 180.0;
                        for (int s = 0; s < 6; s++)
                        {
                            _puffs.Add(new SweptPuff
                            {
                                X = snowmanX + (_rng.NextDouble() - 0.5) * 16,
                                Y = _taskbarTop - 34,
                                Vx = (_rng.NextDouble() - 0.5) * 70,
                                Vy = -50 - _rng.NextDouble() * 45,
                                Radius = 2.1,
                                Life = 0,
                                MaxLife = 0.5
                            });
                        }
                    }
                }
            }
            _wasLeftDown = leftDown;

            if (_snowmanJumpY > 0 || _snowmanJumpVy != 0)
            {
                _snowmanJumpY += _snowmanJumpVy * dt;
                _snowmanJumpVy -= 680.0 * dt;
                if (_snowmanJumpY <= 0)
                {
                    _snowmanJumpY = 0;
                    _snowmanJumpVy = 0;
                }
            }

            for (int i = _puffs.Count - 1; i >= 0; i--)
            {
                var pf = _puffs[i];
                pf.Life += dt;
                pf.X += pf.Vx * dt;
                pf.Y += pf.Vy * dt;
                pf.Vy += 120.0 * dt;
                if (pf.Life >= pf.MaxLife) _puffs.RemoveAt(i);
            }

            for (int pIdx = _penguins.Count - 1; pIdx >= 0; pIdx--)
            {
                var p = _penguins[pIdx];
                if (!p.Active)
                {
                    _penguins.RemoveAt(pIdx);
                    continue;
                }
                if (p.Phase == 0)
                {
                    p.WaitTimer -= dt;
                    if (p.WaitTimer <= 0)
                    {
                        p.Phase = (p.CurrentJob != null && p.CurrentJob.IsTaskbar) ? 1 : 2;
                    }
                    continue;
                }

                if (p.JumpY > 0 || p.JumpVy != 0)
                {
                    p.JumpY += p.JumpVy * dt;
                    p.JumpVy -= 760.0 * dt;
                    if (p.JumpY <= 0)
                    {
                        p.JumpY = 0;
                        p.JumpVy = 0;
                    }
                }

                p.Cycle += dt * 1.6;
                if (p.Phase == 2)
                {
                    p.HopProgress = Math.Min(1.0, p.HopProgress + dt * 1.9);
                    double t = p.HopProgress;
                    p.X = p.HopStartX + (p.HopEndX - p.HopStartX) * t;
                    double linearY = p.HopStartY + (p.HopEndY - p.HopStartY) * t;
                    p.Y = linearY - Math.Sin(t * Math.PI) * 38.0;
                    if (t >= 1.0)
                    {
                        p.Phase = 1;
                        p.Y = p.HopEndY;
                    }
                }
                else if (p.Phase == 1 && p.CurrentJob != null)
                {
                    var job = p.CurrentJob;
                    if (job.IsTaskbar)
                    {
                        p.Y = _taskbarTop;
                        job.EndX = Math.Max(120, _screenWidth - 24);
                        if (ShowSnowman && Math.Abs(p.X - snowmanX) < 18.0 && p.JumpY == 0 && p.JumpVy == 0)
                        {
                            p.JumpVy = 215.0;
                        }
                    }
                    else
                    {
                        WindowDriftSurface winSurf;
                        if (_windowDrifts.TryGetValue(job.WindowHwnd, out winSurf))
                        {
                            p.Y = winSurf.Top;
                            job.EndX = winSurf.Left + winSurf.Width - 12;
                        }
                    }

                    double walkSpeed = job.IsTaskbar ? 165.0 : 135.0;
                    p.X += p.Dir * walkSpeed * dt;
                    SweepDriftAtPoint(p.X + p.Dir * 16, p.Y, p.UseShovel ? 28.0 : 22.0, p.Dir);

                    if ((p.Dir == 1 && p.X >= job.EndX) || (p.Dir == -1 && p.X <= job.EndX))
                    {
                        if (p.Jobs.Count > 0)
                        {
                            var nextJob = p.Jobs[0];
                            p.Jobs.RemoveAt(0);
                            p.CurrentJob = nextJob;
                            p.Phase = 2;
                            p.HopProgress = 0;
                            p.HopStartX = p.X;
                            p.HopStartY = p.Y;
                            p.HopEndX = nextJob.StartX;
                            p.HopEndY = nextJob.Y;
                            p.Dir = nextJob.EndX >= nextJob.StartX ? 1 : -1;
                        }
                        else
                        {
                            p.Phase = 3;
                            p.WaveTime = 0;
                        }
                    }
                }
                else if (p.Phase == 3)
                {
                    p.WaveTime += dt;
                    if (p.WaveTime >= 1.15)
                    {
                        p.Phase = 4;
                        p.Dir = 1;
                    }
                }
                else if (p.Phase == 4)
                {
                    p.X += 175.0 * dt;
                    if (p.X > _screenWidth + 48)
                    {
                        p.Active = false;
                        p.CurrentJob = null;
                    }
                }
            }

            double windMult = IsBlizzard ? 2.4 : 1.0;
            double speedMult = IsBlizzard ? 1.85 : 1.0;
            double activeWind = WindSpeed * 14.0 * windMult;

            int targetCount = !SnowEnabled ? 0 : (IsBlizzard ? (int)(FlakeCount * 1.6) : FlakeCount);
            int baseCount = 0;
            for (int i = 0; i < _flakes.Count; i++) if (!_flakes[i].IsAvalanche) baseCount++;
            while (baseCount < targetCount) { _flakes.Add(SpawnFlake(false)); baseCount++; }
            for (int i = _flakes.Count - 1; i >= 0 && baseCount > targetCount; i--)
            {
                if (!_flakes[i].IsAvalanche) { _flakes.RemoveAt(i); baseCount--; }
            }

            for (int i = _flakes.Count - 1; i >= 0; i--)
            {
                var f = _flakes[i];
                if (!f.IsAvalanche)
                {
                    double desiredRadius = Math.Max(1.4, (BaseSize * 0.5) * f.Z);
                    if (f.Shape == 5) desiredRadius *= 1.55;
                    f.Radius += (desiredRadius - f.Radius) * 0.1;
                }

                double sway = Math.Sin(_time * f.DriftFreq + f.Phase) * (18.0 + Turbulence * 48.0) * f.Z;
                double targetVx = activeWind * f.Z + sway;
                double targetVy = (42.0 * FallSpeed * speedMult) * (0.55 + f.Z * 0.65);

                f.Vx += (targetVx - f.Vx) * 0.08;
                f.Vy += (targetVy - f.Vy) * 0.08;

                if (cursorOk)
                {
                    double dx = f.X - cursorX;
                    double dy = f.Y - cursorY;
                    double distSq = dx * dx + dy * dy;
                    if (distSq < 8500 && distSq > 4)
                    {
                        double dist = Math.Sqrt(distSq);
                        double force = (1.0 - dist / 92.0) * 180.0;
                        f.Vx += (dx / dist) * force * dt + mouseVx * 0.15;
                        f.Vy += (dy / dist) * force * dt + mouseVy * 0.15;
                    }
                }

                f.X += f.Vx * dt;
                f.Y += f.Vy * dt;
                f.Angle += f.Spin * dt;

                if (f.X < -20) f.X = _screenWidth + 16;
                if (f.X > _screenWidth + 20) f.X = -16;

                bool collided = false;
                if (SnowEnabled && f.Vy > 0 && AccumulateOnWindows)
                {
                    for (int wIdx = 0; wIdx < _orderedWindows.Count; wIdx++)
                    {
                        var win = _orderedWindows[wIdx];
                        if (f.X >= win.Left + 4 && f.X <= win.Left + win.Width - 4)
                        {
                            bool occluded = false;
                            for (int h = 0; h < wIdx; h++)
                            {
                                var hw = _orderedWindows[h];
                                if (f.X >= hw.Left && f.X <= hw.Left + hw.Width && win.Top >= hw.Top && win.Top <= hw.Top + hw.Height)
                                {
                                    occluded = true;
                                    break;
                                }
                            }
                            if (!occluded)
                            {
                                int bIdx = (int)((f.X - win.Left) / BucketWidth);
                                if (bIdx >= 0 && bIdx < win.Buckets.Length)
                                {
                                    double surfaceY = win.Top - win.Buckets[bIdx];
                                    if (f.Y >= surfaceY && f.Y <= win.Top + 10)
                                    {
                                        if (win.Buckets[bIdx] < 18.0)
                                        {
                                            double add = Math.Max(0.32, f.Radius * 0.26);
                                            win.Buckets[bIdx] += add;
                                            if (bIdx > 0) win.Buckets[bIdx - 1] = Math.Max(win.Buckets[bIdx - 1], win.Buckets[bIdx] * 0.72);
                                            if (bIdx < win.Buckets.Length - 1) win.Buckets[bIdx + 1] = Math.Max(win.Buckets[bIdx + 1], win.Buckets[bIdx] * 0.72);
                                        }
                                        collided = true;
                                        break;
                                    }
                                }
                            }
                        }
                    }
                }

                if (!collided && SnowEnabled && AccumulateOnTaskbar)
                {
                    int bIdx = (int)(f.X / BucketWidth);
                    if (bIdx >= 0 && bIdx < _taskbarDrift.Length)
                    {
                        double surfaceY = _taskbarTop - _taskbarDrift[bIdx];
                        if (f.Y >= surfaceY && f.Y <= _taskbarTop + 14)
                        {
                            if (_taskbarDrift[bIdx] < 24.0)
                            {
                                double add = Math.Max(0.35, f.Radius * 0.32);
                                _taskbarDrift[bIdx] += add;
                                if (bIdx > 0) _taskbarDrift[bIdx - 1] = Math.Max(_taskbarDrift[bIdx - 1], _taskbarDrift[bIdx] * 0.72);
                                if (bIdx < _taskbarDrift.Length - 1) _taskbarDrift[bIdx + 1] = Math.Max(_taskbarDrift[bIdx + 1], _taskbarDrift[bIdx] * 0.72);
                            }
                            collided = true;
                        }
                    }
                }

                if (collided || f.Y > _screenHeight + 20)
                {
                    if (f.IsAvalanche || !SnowEnabled)
                    {
                        _flakes.RemoveAt(i);
                    }
                    else
                    {
                        _flakes[i] = SpawnFlake(false);
                    }
                }
            }

            if (AccumulateOnTaskbar)
            {
                for (int b = 1; b < _taskbarDrift.Length - 1; b++)
                {
                    double avg = (_taskbarDrift[b - 1] + _taskbarDrift[b] * 2.0 + _taskbarDrift[b + 1]) * 0.25;
                    _taskbarDrift[b] += (avg - _taskbarDrift[b]) * 0.06;
                }
            }

            if (AccumulateOnWindows)
            {
                foreach (var win in _windowDrifts.Values)
                {
                    for (int b = 1; b < win.Buckets.Length - 1; b++)
                    {
                        double avg = (win.Buckets[b - 1] + win.Buckets[b] * 2.0 + win.Buckets[b + 1]) * 0.25;
                        win.Buckets[b] += (avg - win.Buckets[b]) * 0.06;
                    }
                }
            }

            InvalidateVisual();
        }

        private void DrawUnitGeometry(DrawingContext dc, Geometry geo, Brush fill, Pen pen, double cx, double cy, double scale, double angleRad)
        {
            var m = new Matrix();
            m.Scale(scale, scale);
            m.Rotate(angleRad * (180.0 / Math.PI));
            m.Translate(cx, cy);
            dc.PushTransform(new MatrixTransform(m));
            dc.DrawGeometry(fill, pen, geo);
            dc.Pop();
        }

        private void DrawLeaf(DrawingContext dc, Geometry leafGeo, Brush fill, double cx, double cy, double lr, double angleRad, bool ginkgoStem)
        {
            var m = new Matrix();
            m.Scale(lr, lr);
            m.Rotate(angleRad * (180.0 / Math.PI));
            m.Translate(cx, cy);
            dc.PushTransform(new MatrixTransform(m));
            dc.DrawGeometry(fill, null, leafGeo);
            dc.DrawLine(_autumnStemPen, new Point(0, ginkgoStem ? 0.65 : -0.68), new Point(0, 1.18));
            dc.Pop();
        }

        private void DrawSnowman(DrawingContext dc, double sx, double sy, double jumpY)
        {
            double by = sy - jumpY;
            dc.DrawEllipse(_shadowBrush, null, new Point(sx, sy + 1), 16, 3.2);

            dc.DrawLine(_twigPen, new Point(sx - 10, by - 28), new Point(sx - 21, by - 35));
            dc.DrawLine(_twigPen, new Point(sx + 10, by - 28), new Point(sx + 21, by - 35));

            dc.DrawEllipse(_snowmanBodyBrush, _snowmanOutlinePen, new Point(sx, by - 12), 13.5, 13.5);
            dc.DrawEllipse(_snowmanBodyBrush, _snowmanOutlinePen, new Point(sx, by - 28), 10.5, 10.5);

            dc.DrawEllipse(_hatBrush, null, new Point(sx, by - 30), 1.5, 1.5);
            dc.DrawEllipse(_hatBrush, null, new Point(sx, by - 24.5), 1.5, 1.5);
            dc.DrawEllipse(_hatBrush, null, new Point(sx, by - 14), 1.6, 1.6);

            Brush scarf = IsAutumn ? (Brush)_autumnScarfBrush : _penguinScarfCoralBrush;
            Brush hatBand = IsAutumn ? (Brush)_autumnHatBandBrush : _penguinScarfBlueBrush;
            dc.DrawRoundedRectangle(scarf, null, new Rect(sx - 8.5, by - 37.5, 17, 4.2), 2, 2);
            dc.DrawRoundedRectangle(scarf, null, new Rect(sx + 3.5, by - 36, 4, 9), 1.8, 1.8);

            dc.DrawEllipse(_snowmanBodyBrush, _snowmanOutlinePen, new Point(sx, by - 43.5), 8.2, 8.2);
            dc.DrawEllipse(_hatBrush, null, new Point(sx - 2.8, by - 45.2), 1.35, 1.35);
            dc.DrawEllipse(_hatBrush, null, new Point(sx + 2.8, by - 45.2), 1.35, 1.35);

            var nose = new StreamGeometry();
            using (var ctx = nose.Open())
            {
                ctx.BeginFigure(new Point(sx, by - 43.8), true, true);
                ctx.LineTo(new Point(sx + 7.5, by - 42.5), true, false);
                ctx.LineTo(new Point(sx, by - 41.2), true, false);
            }
            nose.Freeze();
            dc.DrawGeometry(_penguinBeakBrush, null, nose);

            dc.DrawRoundedRectangle(_hatBrush, null, new Rect(sx - 10.5, by - 52.2, 21, 3), 1.5, 1.5);
            dc.DrawRoundedRectangle(_hatBrush, null, new Rect(sx - 6.5, by - 62.5, 13, 11), 2, 2);
            dc.DrawRectangle(hatBand, null, new Rect(sx - 6.5, by - 54.5, 13, 2.2));
        }

        private void DrawPenguin(DrawingContext dc, PenguinAgent p)
        {
            if (!p.Active || p.Phase == 0) return;
            bool isWaving = p.Phase == 3;
            double waddle = (p.Phase == 1 || p.Phase == 4) ? Math.Sin(p.Cycle * 6.0) : 0;
            double bounce = (p.Phase == 1 || p.Phase == 4) ? Math.Abs(Math.Sin(p.Cycle * 6.0)) * 2.5 : 0;
            double py = p.Y - bounce - p.JumpY;

            dc.DrawEllipse(_shadowBrush, null, new Point(p.X, p.Y + 1), 13.5, 3.0);

            dc.PushTransform(new TranslateTransform(p.X, py));
            if (!isWaving)
            {
                dc.PushTransform(new ScaleTransform(p.Dir, 1));
            }
            dc.PushTransform(new RotateTransform(waddle * 4.2));

            dc.DrawEllipse(_penguinBeakBrush, null, new Point(-4.5 + waddle * 3.5, -2), 4.8, 2.2);
            dc.DrawEllipse(_penguinBeakBrush, null, new Point(4.5 - waddle * 3.5, -2), 4.8, 2.2);
            dc.DrawEllipse(_penguinBodyBrush, null, new Point(0, -16.5), 13.2, 15.5);
            dc.DrawEllipse(_penguinBellyBrush, null, new Point(isWaving ? 0 : 2.2, -15.5), 9.2, 11.8);
            dc.DrawEllipse(_penguinBodyBrush, null, new Point(0, -32.5), 11.2, 11.2);

            if (isWaving)
            {
                dc.DrawEllipse(_penguinBellyBrush, null, new Point(-3.5, -31.8), 4.0, 5.0);
                dc.DrawEllipse(_penguinBellyBrush, null, new Point(3.5, -31.8), 4.0, 5.0);
                dc.DrawEllipse(_penguinBodyBrush, null, new Point(-4.0, -33.0), 1.9, 1.9);
                dc.DrawEllipse(_penguinBodyBrush, null, new Point(4.0, -33.0), 1.9, 1.9);
                dc.DrawEllipse(_penguinBellyBrush, null, new Point(-3.5, -33.6), 0.7, 0.7);
                dc.DrawEllipse(_penguinBellyBrush, null, new Point(4.5, -33.6), 0.7, 0.7);
                dc.DrawEllipse(_cheekBrush, null, new Point(-6.2, -30.0), 2.2, 1.3);
                dc.DrawEllipse(_cheekBrush, null, new Point(6.2, -30.0), 2.2, 1.3);
                dc.DrawEllipse(_penguinBeakBrush, null, new Point(0, -29.8), 2.8, 2.0);
            }
            else
            {
                dc.DrawEllipse(_penguinBellyBrush, null, new Point(3.2, -31.8), 5.8, 6.2);
                dc.DrawEllipse(_penguinBodyBrush, null, new Point(4.8, -33.2), 2.0, 2.0);
                dc.DrawEllipse(_penguinBellyBrush, null, new Point(5.4, -33.8), 0.7, 0.7);
                dc.DrawEllipse(_cheekBrush, null, new Point(2.2, -29.8), 2.2, 1.3);
                dc.DrawEllipse(_penguinBeakBrush, null, new Point(10.8, -30.0), 4.2, 2.0);
            }

            dc.DrawRoundedRectangle(p.ScarfBrush, null, new Rect(-10.2, -25.0, 20.4, 4.8), 2.4, 2.4);

            if (!isWaving)
            {
                double swing = (p.Phase == 1) ? Math.Sin(p.Cycle * 9.0) * 5.0 : 0;
                if (p.UseShovel)
                {
                    dc.DrawLine(_shovelHandlePen, new Point(1, -24), new Point(17 + swing * 0.7, -5));
                    dc.DrawEllipse(null, _shovelGripPen, new Point(-0.5, -25.5), 2.4, 2.4);
                    dc.DrawRoundedRectangle(_shovelBladeBrush, null, new Rect(14 + swing * 0.7, -8, 10, 7), 2, 2);
                }
                else
                {
                    dc.DrawLine(_broomStickPen, new Point(1, -24), new Point(16 + swing, -3));
                    dc.DrawLine(_broomBandPen, new Point(12 + swing, -6.5), new Point(17 + swing, -5.5));
                    dc.DrawRectangle(_broomBrush, null, new Rect(12 + swing, -6, 9, 6));
                }
            }
            else
            {
                double waveAng = -35.0 + Math.Sin(p.WaveTime * 10.0) * 24.0;
                dc.PushTransform(new TranslateTransform(11, -20));
                dc.PushTransform(new RotateTransform(waveAng));
                dc.DrawEllipse(_penguinBodyBrush, null, new Point(5, 0), 6.8, 3.0);
                dc.Pop();
                dc.Pop();
            }

            dc.Pop();
            if (!isWaving) dc.Pop();
            dc.Pop();
        }

        protected override void OnRender(DrawingContext dc)
        {
            base.OnRender(dc);

            if (AccumulateOnWindows)
            {
                Brush winDriftBrush = IsAutumn ? (Brush)_autumnDriftBrush : _alphaBrushes[9];
                for (int w = _orderedWindows.Count - 1; w >= 0; w--)
                {
                    var win = _orderedWindows[w];
                    Geometry clipGeo = null;
                    for (int h = 0; h < w; h++)
                    {
                        var hw = _orderedWindows[h];
                        if (hw.Left < win.Left + win.Width && hw.Left + hw.Width > win.Left &&
                            hw.Top < win.Top + 4 && hw.Top + hw.Height > win.Top - 22)
                        {
                            if (clipGeo == null)
                            {
                                clipGeo = new RectangleGeometry(new Rect(win.Left - 2, win.Top - 24, win.Width + 4, 28));
                            }
                            clipGeo = new CombinedGeometry(
                                GeometryCombineMode.Exclude,
                                clipGeo,
                                new RectangleGeometry(new Rect(hw.Left, hw.Top, hw.Width, hw.Height))
                            );
                        }
                    }

                    if (clipGeo != null)
                    {
                        clipGeo.Freeze();
                        dc.PushClip(clipGeo);
                    }

                    for (int b = 0; b < win.Buckets.Length; b++)
                    {
                        double h = win.Buckets[b];
                        if (h > 0.4)
                        {
                            double bx = win.Left + b * BucketWidth;
                            dc.DrawRectangle(winDriftBrush, null, new Rect(bx, win.Top - h, BucketWidth + 0.5, h + 1));
                        }
                    }

                    if (clipGeo != null)
                    {
                        dc.Pop();
                    }
                }
            }

            if (AccumulateOnTaskbar)
            {
                Brush driftBrush = IsAutumn ? (Brush)_autumnDriftBrush : _alphaBrushes[9];
                for (int b = 0; b < _taskbarDrift.Length; b++)
                {
                    double h = _taskbarDrift[b];
                    if (h > 0.4)
                    {
                        double bx = b * BucketWidth;
                        dc.DrawRectangle(driftBrush, null, new Rect(bx, _taskbarTop - h, BucketWidth + 0.5, h + 1));
                    }
                }
            }

            if (ShowSnowman)
            {
                double snowmanX = Math.Max(120, _screenWidth * 0.78);
                DrawSnowman(dc, snowmanX, _taskbarTop, _snowmanJumpY);
            }

            for (int i = 0; i < _flakes.Count; i++)
            {
                var f = _flakes[i];
                int bIdx = Math.Min(10, Math.Max(1, (int)Math.Round(f.Opacity * 10)));

                if (IsAutumn)
                {
                    int cIdx = (f.ColorIndex % _autumnBrushes.Length + _autumnBrushes.Length) % _autumnBrushes.Length;
                    var leafBrush = _autumnBrushes[cIdx][bIdx];

                    if (f.Shape == 4) // Pixel leaf
                    {
                        double s = Math.Max(2.5, Math.Round(f.Radius * 1.85));
                        dc.DrawRectangle(leafBrush, null, new Rect(Math.Round(f.X), Math.Round(f.Y), s, s));
                    }
                    else if (f.Shape == 5) // Bokeh leaf glow
                    {
                        int softIdx = Math.Max(1, bIdx / 2);
                        dc.DrawEllipse(_autumnBrushes[cIdx][softIdx], null, new Point(f.X, f.Y), f.Radius, f.Radius);
                    }
                    else if (f.Shape == 1) // Maple Leaf
                    {
                        DrawLeaf(dc, _mapleLeafGeo, leafBrush, f.X, f.Y, Math.Max(2.6, f.Radius * 1.65), f.Angle, false);
                    }
                    else if (f.Shape == 2) // Ginkgo Leaf
                    {
                        DrawLeaf(dc, _ginkgoLeafGeo, leafBrush, f.X, f.Y, Math.Max(2.4, f.Radius * 1.55), f.Angle, true);
                    }
                    else if (f.Shape == 3) // Oak Leaf
                    {
                        DrawLeaf(dc, _oakLeafGeo, leafBrush, f.X, f.Y, Math.Max(2.5, f.Radius * 1.60), f.Angle, false);
                    }
                    else // Birch Leaf (default / circle)
                    {
                        DrawLeaf(dc, _birchLeafGeo, leafBrush, f.X, f.Y, Math.Max(2.2, f.Radius * 1.45), f.Angle, false);
                    }
                    continue;
                }

                var brush = _alphaBrushes[bIdx];

                if (f.Shape == 4) // Pixel
                {
                    double s = Math.Max(2, Math.Round(f.Radius * 1.6));
                    dc.DrawRectangle(brush, null, new Rect(Math.Round(f.X), Math.Round(f.Y), s, s));
                }
                else if (f.Shape == 3 && f.Radius >= 2.4) // Crystal
                {
                    var pen = _crystalPens[bIdx];
                    double r = f.Radius * 1.35;
                    for (int arm = 0; arm < 3; arm++)
                    {
                        double a = f.Angle + arm * (Math.PI / 3.0);
                        double dx = Math.Cos(a) * r;
                        double dy = Math.Sin(a) * r;
                        dc.DrawLine(pen, new Point(f.X - dx, f.Y - dy), new Point(f.X + dx, f.Y + dy));
                    }
                }
                else if (f.Shape == 1 && f.Radius >= 2.0) // Star
                {
                    DrawUnitGeometry(dc, _starUnitGeo, brush, null, f.X, f.Y, f.Radius, f.Angle);
                }
                else if (f.Shape == 2 && f.Radius >= 2.0) // Geometric
                {
                    int fillIdx = Math.Max(1, (int)(bIdx * 0.65));
                    DrawUnitGeometry(dc, _hexUnitGeo, null, _unitGeoPens[bIdx], f.X, f.Y, f.Radius, f.Angle);
                    if (f.Radius >= 2.3)
                    {
                        DrawUnitGeometry(dc, _triUnitGeo, _alphaBrushes[fillIdx], null, f.X, f.Y, f.Radius, f.Angle);
                    }
                }
                else if (f.Shape == 5) // Bokeh
                {
                    int softIdx = Math.Max(1, bIdx / 2);
                    dc.DrawEllipse(_alphaBrushes[softIdx], null, new Point(f.X, f.Y), f.Radius, f.Radius);
                }
                else // Circle
                {
                    dc.DrawEllipse(brush, null, new Point(f.X, f.Y), f.Radius, f.Radius);
                }
            }

            for (int i = 0; i < _puffs.Count; i++)
            {
                var pf = _puffs[i];
                double alpha = Math.Max(0, 1.0 - pf.Life / pf.MaxLife);
                int idx = Math.Min(10, Math.Max(1, (int)Math.Round(alpha * 9.0)));
                if (IsAutumn)
                {
                    int cIdx = (pf.ColorIndex % _autumnBrushes.Length + _autumnBrushes.Length) % _autumnBrushes.Length;
                    dc.DrawEllipse(_autumnBrushes[cIdx][idx], null, new Point(pf.X, pf.Y), pf.Radius * 1.25, pf.Radius * 0.8);
                }
                else
                {
                    dc.DrawEllipse(_alphaBrushes[idx], null, new Point(pf.X, pf.Y), pf.Radius, pf.Radius);
                }
            }

            for (int i = 0; i < _penguins.Count; i++)
            {
                DrawPenguin(dc, _penguins[i]);
            }
        }
    }

    public class SettingsWindow : Window
    {
        public bool AllowRealClose = false;
        public Action OnThemeToggled;
        private readonly SnowCanvasElement _snow;
        private readonly Action _onExitRequested;
        private const string RunKeyPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string AppRunName = "FrostScreen";

        private TextBlock _titleBlock;
        private TextBlock _subtitleBlock;
        private Button _btnWinter;
        private Button _btnAutumn;
        private CheckBox _snowToggle;
        private Button _clearBtn;
        private TextBlock _shapeHeader;
        private ComboBox _shapeCombo;
        private CheckBox _winAccumCheck;
        private CheckBox _accumCheck;
        private Button _hideBtn;
        private bool _updatingShapeCombo = false;

        public SettingsWindow(SnowCanvasElement snow, Action onExitRequested)
        {
            _snow = snow;
            _onExitRequested = onExitRequested;

            Title = "FrostScreen Studio";
            Width = 436;
            Height = 680;
            ResizeMode = ResizeMode.CanMinimize;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            Background = new SolidColorBrush(Color.FromRgb(11, 13, 18));
            Foreground = new SolidColorBrush(Color.FromRgb(244, 244, 245));
            FontFamily = new FontFamily("Segoe UI");

            Closing += (s, e) =>
            {
                if (!AllowRealClose)
                {
                    e.Cancel = true;
                    Hide();
                }
            };

            BuildUi();
            SyncThemeUi();
        }

        private TextBlock MakeLabel(string text, bool isHeader)
        {
            return new TextBlock
            {
                Text = text,
                FontSize = isHeader ? 13 : 12,
                FontWeight = isHeader ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = new SolidColorBrush(isHeader ? Color.FromRgb(244, 244, 245) : Color.FromRgb(161, 161, 170)),
                Margin = new Thickness(0, isHeader ? 12 : 4, 0, 5)
            };
        }

        private Border MakeSectionCard(UIElement child)
        {
            return new Border
            {
                Background = new SolidColorBrush(Color.FromRgb(17, 20, 27)),
                BorderBrush = new SolidColorBrush(Color.FromRgb(34, 39, 49)),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(14, 12, 14, 12),
                Margin = new Thickness(0, 0, 0, 10),
                Child = child
            };
        }

        private Button MakeButton(string label, bool primary)
        {
            var normalBg = new SolidColorBrush(primary ? Color.FromRgb(244, 244, 245) : Color.FromRgb(27, 32, 44));
            var hoverBg = new SolidColorBrush(primary ? Colors.White : Color.FromRgb(39, 46, 61));
            var btn = new Button
            {
                Content = label,
                Padding = new Thickness(12, 7, 12, 7),
                Margin = new Thickness(0, 0, 8, 6),
                Cursor = System.Windows.Input.Cursors.Hand,
                Background = normalBg,
                Foreground = new SolidColorBrush(primary ? Color.FromRgb(9, 9, 11) : Color.FromRgb(228, 228, 231)),
                BorderBrush = new SolidColorBrush(primary ? Color.FromRgb(244, 244, 245) : Color.FromRgb(46, 53, 68)),
                BorderThickness = new Thickness(1),
                FontSize = 12,
                FontWeight = primary ? FontWeights.SemiBold : FontWeights.Medium
            };
            var template = new ControlTemplate(typeof(Button));
            var border = new FrameworkElementFactory(typeof(Border));
            border.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Button.BackgroundProperty));
            border.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Button.BorderBrushProperty));
            border.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Button.BorderThicknessProperty));
            border.SetValue(Border.CornerRadiusProperty, new CornerRadius(6));
            border.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Button.PaddingProperty));
            var cp = new FrameworkElementFactory(typeof(ContentPresenter));
            cp.SetValue(ContentPresenter.HorizontalAlignmentProperty, HorizontalAlignment.Center);
            cp.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
            border.AppendChild(cp);
            template.VisualTree = border;
            btn.Template = template;
            btn.MouseEnter += (s, e) => btn.Background = hoverBg;
            btn.MouseLeave += (s, e) => btn.Background = normalBg;
            return btn;
        }

        private void StyleSeasonButton(Button btn, bool active, bool autumnColor)
        {
            if (active)
            {
                btn.Background = new SolidColorBrush(autumnColor ? Color.FromRgb(245, 158, 11) : Color.FromRgb(56, 189, 248));
                btn.Foreground = new SolidColorBrush(Color.FromRgb(9, 9, 11));
                btn.BorderBrush = new SolidColorBrush(autumnColor ? Color.FromRgb(251, 191, 36) : Color.FromRgb(125, 211, 252));
                btn.FontWeight = FontWeights.SemiBold;
            }
            else
            {
                btn.Background = new SolidColorBrush(Color.FromRgb(27, 32, 44));
                btn.Foreground = new SolidColorBrush(Color.FromRgb(203, 213, 225));
                btn.BorderBrush = new SolidColorBrush(Color.FromRgb(46, 53, 68));
                btn.FontWeight = FontWeights.Medium;
            }
        }

        public void SyncThemeUi()
        {
            bool autumn = _snow.IsAutumn;
            if (_titleBlock != null) _titleBlock.Text = autumn ? "FrostScreen Autumn Leaves" : "FrostScreen Desktop Snow";
            if (_subtitleBlock != null) _subtitleBlock.Text = autumn ? "Adjust falling autumn leaves, leaf shapes, and penguin timer." : "Adjust live snowfall, snowflake shapes, and penguin timer.";
            if (_btnWinter != null) StyleSeasonButton(_btnWinter, !autumn, false);
            if (_btnAutumn != null) StyleSeasonButton(_btnAutumn, autumn, true);
            if (_snowToggle != null) _snowToggle.Content = autumn ? "Falling Leaves Enabled (On / Off)" : "Snowfall Enabled (On / Off)";
            if (_clearBtn != null) _clearBtn.Content = autumn ? "Clear Leaves Now" : "Clear Snow Now";
            if (_shapeHeader != null) _shapeHeader.Text = autumn ? "Autumn Leaf Shapes" : "Snowflake Shapes";
            if (_winAccumCheck != null) _winAccumCheck.Content = autumn ? "Accumulate leaves on open Windows" : "Accumulate snow on open Windows";
            if (_accumCheck != null) _accumCheck.Content = autumn ? "Accumulate leaves on Windows Taskbar" : "Accumulate snow on Windows Taskbar";
            if (_hideBtn != null) _hideBtn.Content = autumn ? "Hide to Tray (Keep Falling)" : "Hide to Tray (Keep Snowing)";

            if (_shapeCombo != null)
            {
                _updatingShapeCombo = true;
                int sel = Math.Max(0, Math.Min(5, _snow.FlakeShape));
                _shapeCombo.Items.Clear();
                string[] labels = autumn
                    ? new string[] { "Birch Leaf", "Maple Leaf", "Ginkgo Leaf", "Oak Leaf", "Pixel Leaf", "Warm Bokeh" }
                    : new string[] { "Circle", "Star (6-Point)", "Geometric", "Crystal", "Pixel", "Bokeh Glow" };
                for (int i = 0; i < labels.Length; i++) _shapeCombo.Items.Add(labels[i]);
                _shapeCombo.SelectedIndex = sel;
                _updatingShapeCombo = false;
            }
        }

        private bool IsStartupEnabled()
        {
            try
            {
                using (var key = Registry.CurrentUser.OpenSubKey(RunKeyPath, false))
                {
                    return key != null && key.GetValue(AppRunName) != null;
                }
            }
            catch { return false; }
        }

        private void SetStartupEnabled(bool enable)
        {
            try
            {
                using (var key = Registry.CurrentUser.CreateSubKey(RunKeyPath))
                {
                    if (key == null) return;
                    if (enable)
                    {
                        var entry = Assembly.GetEntryAssembly();
                        string exePath = entry != null ? entry.Location : Process.GetCurrentProcess().MainModule.FileName;
                        key.SetValue(AppRunName, '"' + exePath + '"' + " --tray");
                    }
                    else
                    {
                        key.DeleteValue(AppRunName, false);
                    }
                }
            }
            catch { }
        }

        private void BuildUi()
        {
            var scroll = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(18) };
            var root = new StackPanel();
            scroll.Content = root;
            Content = scroll;

            _titleBlock = new TextBlock
            {
                Text = "FrostScreen Desktop Snow",
                FontSize = 18,
                FontWeight = FontWeights.Bold,
                Foreground = Brushes.White
            };
            root.Children.Add(_titleBlock);
            _subtitleBlock = new TextBlock
            {
                Text = "Adjust live snowfall, snowflake shapes, and penguin timer.",
                FontSize = 12,
                Foreground = new SolidColorBrush(Color.FromRgb(148, 163, 184)),
                Margin = new Thickness(0, 2, 0, 12)
            };
            root.Children.Add(_subtitleBlock);

            // Season Theme Card (Winter Snow vs Autumn Leaves)
            var seasonPanel = new StackPanel();
            seasonPanel.Children.Add(MakeLabel("Season Mode (Winter / Herfstbladeren)", true));
            var seasonRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 2, 0, 0) };
            _btnWinter = new Button
            {
                Content = "Winter Snow",
                Padding = new Thickness(14, 7, 14, 7),
                Margin = new Thickness(0, 0, 8, 0),
                Cursor = System.Windows.Input.Cursors.Hand,
                BorderThickness = new Thickness(1),
                FontSize = 12
            };
            _btnAutumn = new Button
            {
                Content = "Autumn Leaves (Herfstbladeren)",
                Padding = new Thickness(14, 7, 14, 7),
                Cursor = System.Windows.Input.Cursors.Hand,
                BorderThickness = new Thickness(1),
                FontSize = 12
            };
            _btnWinter.Click += (s, e) =>
            {
                _snow.IsAutumn = false;
                _snow.InvalidateVisual();
                SyncThemeUi();
                if (OnThemeToggled != null) OnThemeToggled();
            };
            _btnAutumn.Click += (s, e) =>
            {
                _snow.IsAutumn = true;
                _snow.InvalidateVisual();
                SyncThemeUi();
                if (OnThemeToggled != null) OnThemeToggled();
            };
            seasonRow.Children.Add(_btnWinter);
            seasonRow.Children.Add(_btnAutumn);
            seasonPanel.Children.Add(seasonRow);
            root.Children.Add(MakeSectionCard(seasonPanel));

            // On/Off + Pause Card
            var powerRow = new StackPanel { Orientation = Orientation.Horizontal };
            _snowToggle = new CheckBox
            {
                Content = "Snowfall Enabled (On / Off)",
                IsChecked = _snow.SnowEnabled,
                Foreground = Brushes.White,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 18, 0)
            };
            _snowToggle.Checked += (s, e) => _snow.SnowEnabled = true;
            _snowToggle.Unchecked += (s, e) => _snow.SnowEnabled = false;

            var pauseToggle = new CheckBox
            {
                Content = "Pause",
                IsChecked = _snow.IsPaused,
                Foreground = Brushes.White,
                VerticalAlignment = VerticalAlignment.Center
            };
            pauseToggle.Checked += (s, e) => _snow.IsPaused = true;
            pauseToggle.Unchecked += (s, e) => _snow.IsPaused = false;

            powerRow.Children.Add(_snowToggle);
            powerRow.Children.Add(pauseToggle);
            root.Children.Add(MakeSectionCard(powerRow));

            // Penguin Sweeper & Auto Timer Card
            var penguinPanel = new StackPanel();
            penguinPanel.Children.Add(MakeLabel("Penguin Broom & Auto-Sweep Timer", true));
            var penguinBtnRow = new StackPanel { Orientation = Orientation.Horizontal };
            var sendPenguinBtn = MakeButton("Send Penguin with Broom", true);
            sendPenguinBtn.Click += (s, e) => _snow.SweepWithPenguin();
            _clearBtn = MakeButton("Clear Snow Now", false);
            _clearBtn.Click += (s, e) => _snow.ClearAccumulation();
            penguinBtnRow.Children.Add(sendPenguinBtn);
            penguinBtnRow.Children.Add(_clearBtn);
            penguinPanel.Children.Add(penguinBtnRow);

            penguinPanel.Children.Add(MakeLabel("Automatic Penguin Timer", false));
            var timerCombo = new ComboBox { Margin = new Thickness(0, 2, 0, 2), Padding = new Thickness(8, 5, 8, 5) };
            int[] timerValues = new int[] { 0, 10, 15, 20, 30, 60 };
            string[] timerLabels = new string[] { "Not automatic (Manual)", "Every 10 minutes", "Every 15 minutes", "Every 20 minutes", "Every 30 minutes", "Every 1 hour" };
            int selectedTimerIdx = 0;
            for (int i = 0; i < timerValues.Length; i++)
            {
                timerCombo.Items.Add(timerLabels[i]);
                if (timerValues[i] == _snow.PenguinTimerMinutes) selectedTimerIdx = i;
            }
            timerCombo.SelectedIndex = selectedTimerIdx;
            timerCombo.SelectionChanged += (s, e) =>
            {
                if (timerCombo.SelectedIndex >= 0 && timerCombo.SelectedIndex < timerValues.Length)
                {
                    _snow.SetPenguinTimer(timerValues[timerCombo.SelectedIndex]);
                }
            };
            penguinPanel.Children.Add(timerCombo);

            var duoCheck = new CheckBox { Content = "Penguin Duo (Broom + Shovel)", IsChecked = _snow.PenguinDuo, Foreground = Brushes.White, Margin = new Thickness(0, 8, 0, 3) };
            duoCheck.Checked += (s, e) => _snow.PenguinDuo = true;
            duoCheck.Unchecked += (s, e) => _snow.PenguinDuo = false;
            penguinPanel.Children.Add(duoCheck);

            var snowmanCheck = new CheckBox { Content = "Taskbar Snowman (click on screen to jump!)", IsChecked = _snow.ShowSnowman, Foreground = Brushes.White, Margin = new Thickness(0, 2, 0, 0) };
            snowmanCheck.Checked += (s, e) => _snow.ShowSnowman = true;
            snowmanCheck.Unchecked += (s, e) => _snow.ShowSnowman = false;
            penguinPanel.Children.Add(snowmanCheck);

            root.Children.Add(MakeSectionCard(penguinPanel));

            // Snowflake / Leaf Shapes Card
            var shapePanel = new StackPanel();
            _shapeHeader = MakeLabel("Snowflake Shapes", true);
            shapePanel.Children.Add(_shapeHeader);
            _shapeCombo = new ComboBox { Margin = new Thickness(0, 2, 0, 8), Padding = new Thickness(8, 5, 8, 5) };
            _shapeCombo.SelectionChanged += (s, e) =>
            {
                if (!_updatingShapeCombo && _shapeCombo.SelectedIndex >= 0)
                {
                    _snow.FlakeShape = _shapeCombo.SelectedIndex;
                    _snow.RefreshExistingShapes();
                }
            };
            shapePanel.Children.Add(_shapeCombo);

            var shapeMixRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 2, 0, 0) };
            var mixedCheck = new CheckBox
            {
                Content = "Mixed Random Shapes",
                IsChecked = _snow.MixedShapes,
                Foreground = Brushes.White,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 12, 0)
            };
            mixedCheck.Checked += (s, e) => { _snow.MixedShapes = true; _snow.RefreshExistingShapes(); };
            mixedCheck.Unchecked += (s, e) => { _snow.MixedShapes = false; _snow.RefreshExistingShapes(); };
            var shuffleBtn = MakeButton("Shuffle Shapes", false);
            shuffleBtn.Click += (s, e) => { _snow.RandomizeAllShapes(); mixedCheck.IsChecked = true; };
            shapeMixRow.Children.Add(mixedCheck);
            shapeMixRow.Children.Add(shuffleBtn);
            shapePanel.Children.Add(shapeMixRow);
            root.Children.Add(MakeSectionCard(shapePanel));

            // Physics & Behavior Card
            var physicsPanel = new StackPanel();
            physicsPanel.Children.Add(MakeLabel("Physics & Desktop Behavior", true));
            AddSlider(physicsPanel, "Particle Density", 50, 800, _snow.FlakeCount, 10, val => _snow.FlakeCount = (int)val, v => ((int)v).ToString());
            AddSlider(physicsPanel, "Fall Speed", 0.4, 4.0, _snow.FallSpeed, 0.1, val => _snow.FallSpeed = val, v => v.ToString("0.0") + "x");
            AddSlider(physicsPanel, "Wind Speed", -10.0, 10.0, _snow.WindSpeed, 0.5, val => _snow.WindSpeed = val, v => v.ToString("0.0") + " m/s");
            AddSlider(physicsPanel, "Turbulence", 0, 100, _snow.Turbulence * 100, 5, val => _snow.Turbulence = val / 100.0, v => ((int)v) + "%");
            AddSlider(physicsPanel, "Particle Size", 3, 14, _snow.BaseSize, 1, val => _snow.BaseSize = val, v => ((int)v) + " px");

            _winAccumCheck = new CheckBox { Content = "Accumulate snow on open Windows", IsChecked = _snow.AccumulateOnWindows, Foreground = Brushes.White, Margin = new Thickness(0, 8, 0, 4) };
            _winAccumCheck.Checked += (s, e) => _snow.AccumulateOnWindows = true;
            _winAccumCheck.Unchecked += (s, e) => { _snow.AccumulateOnWindows = false; _snow.ClearAccumulation(); };
            physicsPanel.Children.Add(_winAccumCheck);

            _accumCheck = new CheckBox { Content = "Accumulate snow on Windows Taskbar", IsChecked = _snow.AccumulateOnTaskbar, Foreground = Brushes.White, Margin = new Thickness(0, 2, 0, 4) };
            _accumCheck.Checked += (s, e) => _snow.AccumulateOnTaskbar = true;
            _accumCheck.Unchecked += (s, e) => { _snow.AccumulateOnTaskbar = false; _snow.ClearAccumulation(); };
            physicsPanel.Children.Add(_accumCheck);

            var wakeCheck = new CheckBox { Content = "Cursor Wind Wake", IsChecked = _snow.CursorWake, Foreground = Brushes.White, Margin = new Thickness(0, 2, 0, 4) };
            wakeCheck.Checked += (s, e) => _snow.CursorWake = true;
            wakeCheck.Unchecked += (s, e) => _snow.CursorWake = false;
            physicsPanel.Children.Add(wakeCheck);

            if (Assembly.GetEntryAssembly() != null)
            {
                var startupCheck = new CheckBox { Content = "Start automatically with Windows", IsChecked = IsStartupEnabled(), Foreground = Brushes.White, Margin = new Thickness(0, 2, 0, 2) };
                startupCheck.Checked += (s, e) => SetStartupEnabled(true);
                startupCheck.Unchecked += (s, e) => SetStartupEnabled(false);
                physicsPanel.Children.Add(startupCheck);
            }
            root.Children.Add(MakeSectionCard(physicsPanel));

            // Footer actions
            var footerRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 4) };
            _hideBtn = MakeButton("Hide to Tray (Keep Snowing)", true);
            _hideBtn.Click += (s, e) => Hide();
            var exitBtn = MakeButton("Exit FrostScreen", false);
            exitBtn.Click += (s, e) => _onExitRequested();
            footerRow.Children.Add(_hideBtn);
            footerRow.Children.Add(exitBtn);
            root.Children.Add(footerRow);
        }

        private void AddSlider(StackPanel parent, string label, double min, double max, double initial, double step, Action<double> onChanged, Func<double, string> formatter)
        {
            var header = new DockPanel { Margin = new Thickness(0, 4, 0, 2) };
            var valText = new TextBlock { Text = formatter(initial), FontSize = 12, Foreground = new SolidColorBrush(Color.FromRgb(125, 211, 252)) };
            DockPanel.SetDock(valText, Dock.Right);
            header.Children.Add(valText);
            header.Children.Add(new TextBlock { Text = label, FontSize = 12, Foreground = new SolidColorBrush(Color.FromRgb(203, 213, 225)) });
            parent.Children.Add(header);

            var slider = new Slider
            {
                Minimum = min,
                Maximum = max,
                Value = Math.Max(min, Math.Min(max, initial)),
                TickFrequency = step,
                IsSnapToTickEnabled = true,
                Margin = new Thickness(0, 0, 0, 4)
            };
            slider.ValueChanged += (s, e) =>
            {
                valText.Text = formatter(slider.Value);
                onChanged(slider.Value);
            };
            parent.Children.Add(slider);
        }
    }

    public static class OverlayRunner
    {
        [DllImport("user32.dll")]
        private static extern int GetWindowLong(IntPtr hwnd, int index);

        [DllImport("user32.dll")]
        private static extern int SetWindowLong(IntPtr hwnd, int index, int newStyle);

        private const int GWL_EXSTYLE = -20;
        private const int WS_EX_TRANSPARENT = 0x00000020;
        private const int WS_EX_TOOLWINDOW = 0x00000080;
        private const int WS_EX_LAYERED = 0x00080000;
        private const int WS_EX_NOACTIVATE = 0x08000000;

        private static Drawing.Icon CreateTrayIcon(bool autumn)
        {
            using (var bmp = new Drawing.Bitmap(16, 16))
            using (var g = Drawing.Graphics.FromImage(bmp))
            using (var pen = new Drawing.Pen(autumn ? Drawing.Color.Orange : Drawing.Color.DeepSkyBlue, 1.8f))
            {
                g.Clear(Drawing.Color.Transparent);
                g.SmoothingMode = Drawing.Drawing2D.SmoothingMode.AntiAlias;
                if (autumn)
                {
                    using (var fill = new Drawing.SolidBrush(Drawing.Color.Orange))
                    {
                        g.FillEllipse(fill, 4, 2, 8, 10);
                    }
                    g.DrawLine(pen, 8, 11, 8, 15);
                }
                else
                {
                    g.DrawLine(pen, 8, 1, 8, 15);
                    g.DrawLine(pen, 1, 8, 15, 8);
                    g.DrawLine(pen, 3, 3, 13, 13);
                    g.DrawLine(pen, 13, 3, 3, 13);
                }
                return Drawing.Icon.FromHandle(bmp.GetHicon());
            }
        }

        public static void Run()
        {
            Run(false);
        }

        public static void Run(bool trayOnly)
        {
            bool createdNew = true;
            Mutex instanceMutex = null;
            EventWaitHandle openSettingsEvent = null;
            try
            {
                instanceMutex = new Mutex(true, "FrostScreen_SingleInstance_Mutex", out createdNew);
                openSettingsEvent = new EventWaitHandle(false, EventResetMode.AutoReset, "FrostScreen_OpenSettings_Event");
                if (!createdNew)
                {
                    openSettingsEvent.Set();
                    return;
                }
            }
            catch { }

            Forms.Application.EnableVisualStyles();
            var app = new Application();
            double vLeft = SystemParameters.VirtualScreenLeft;
            double vTop = SystemParameters.VirtualScreenTop;
            double vWidth = SystemParameters.VirtualScreenWidth;
            double vHeight = SystemParameters.VirtualScreenHeight;
            double taskbarTop = SystemParameters.WorkArea.Bottom - vTop;

            var snow = new SnowCanvasElement(vWidth, vHeight, taskbarTop);

            var win = new Window
            {
                Title = "FrostScreen Overlay",
                Left = vLeft,
                Top = vTop,
                Width = vWidth,
                Height = vHeight,
                WindowStyle = WindowStyle.None,
                ResizeMode = ResizeMode.NoResize,
                AllowsTransparency = true,
                Background = Brushes.Transparent,
                Topmost = true,
                ShowInTaskbar = false,
                IsHitTestVisible = false,
                Content = snow
            };

            win.SourceInitialized += (s, e) =>
            {
                var hwnd = new WindowInteropHelper(win).Handle;
                snow.OverlayHwnd = hwnd;
                int ex = GetWindowLong(hwnd, GWL_EXSTYLE);
                SetWindowLong(hwnd, GWL_EXSTYLE, ex | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW | WS_EX_LAYERED | WS_EX_NOACTIVATE);
            };

            Forms.NotifyIcon tray = null;
            Drawing.Icon winterIcon = CreateTrayIcon(false);
            Drawing.Icon autumnIcon = CreateTrayIcon(true);
            SettingsWindow settings = null;

            Action openSettings = () =>
            {
                if (settings == null) return;
                if (!settings.IsVisible) settings.Show();
                if (settings.WindowState == WindowState.Minimized) settings.WindowState = WindowState.Normal;
                settings.Activate();
                settings.Topmost = true;
                settings.Topmost = false;
                settings.Focus();
            };

            var timer = new DispatcherTimer(DispatcherPriority.Render);
            timer.Interval = TimeSpan.FromMilliseconds(16);
            DateTime lastTick = DateTime.UtcNow;
            int ipcCheckCounter = 0;
            timer.Tick += (s, e) =>
            {
                var now = DateTime.UtcNow;
                double dt = Math.Min(0.05, (now - lastTick).TotalSeconds);
                lastTick = now;
                snow.Step(dt);

                if (openSettingsEvent != null)
                {
                    ipcCheckCounter++;
                    if (ipcCheckCounter >= 12)
                    {
                        ipcCheckCounter = 0;
                        try
                        {
                            if (openSettingsEvent.WaitOne(0))
                            {
                                openSettings();
                            }
                        }
                        catch { }
                    }
                }
            };

            Action shutdownAll = () =>
            {
                timer.Stop();
                if (settings != null)
                {
                    settings.AllowRealClose = true;
                    settings.Close();
                }
                if (tray != null)
                {
                    tray.Visible = false;
                    tray.Dispose();
                }
                try { winterIcon.Dispose(); } catch { }
                try { autumnIcon.Dispose(); } catch { }
                if (openSettingsEvent != null)
                {
                    try { openSettingsEvent.Close(); } catch { }
                }
                if (instanceMutex != null)
                {
                    try { instanceMutex.ReleaseMutex(); instanceMutex.Dispose(); } catch { }
                }
                app.Shutdown();
            };

            settings = new SettingsWindow(snow, shutdownAll);
            settings.SourceInitialized += (s, e) =>
            {
                snow.SettingsHwnd = new WindowInteropHelper(settings).Handle;
            };

            tray = new Forms.NotifyIcon
            {
                Icon = snow.IsAutumn ? autumnIcon : winterIcon,
                Text = snow.IsAutumn ? "FrostScreen Autumn Leaves (Click for Settings)" : "FrostScreen Desktop Snow (Click for Settings)",
                Visible = true
            };
            tray.DoubleClick += (s, e) => openSettings();
            tray.MouseClick += (s, e) =>
            {
                if (e.Button == Forms.MouseButtons.Left) openSettings();
            };

            var menu = new Forms.ContextMenuStrip();
            var settingsItem = new Forms.ToolStripMenuItem("Open Settings...");
            settingsItem.Font = new Drawing.Font(settingsItem.Font, Drawing.FontStyle.Bold);
            settingsItem.Click += (s, e) => openSettings();

            var autumnItem = new Forms.ToolStripMenuItem("Autumn Leaves Mode (Herfstbladeren)");
            autumnItem.Checked = snow.IsAutumn;

            var toggleItem = new Forms.ToolStripMenuItem("");
            var pauseItem = new Forms.ToolStripMenuItem("");
            var blizzardItem = new Forms.ToolStripMenuItem("Blizzard / Wind Gust Mode");
            var mixShapesItem = new Forms.ToolStripMenuItem("Randomize Mixed Shapes");
            var penguinItem = new Forms.ToolStripMenuItem("");
            var duoItem = new Forms.ToolStripMenuItem("Penguin Duo (Broom + Shovel)");
            duoItem.Checked = snow.PenguinDuo;
            var snowmanItem = new Forms.ToolStripMenuItem("Taskbar Snowman");
            snowmanItem.Checked = snow.ShowSnowman;
            var winSnowItem = new Forms.ToolStripMenuItem("");
            winSnowItem.Checked = snow.AccumulateOnWindows;
            var clearItem = new Forms.ToolStripMenuItem("");
            var exitItem = new Forms.ToolStripMenuItem("Exit FrostScreen");

            Action syncTrayLabels = () =>
            {
                bool a = snow.IsAutumn;
                autumnItem.Checked = a;
                toggleItem.Text = snow.SnowEnabled ? (a ? "Turn Leaves Off" : "Turn Snow Off") : (a ? "Turn Leaves On" : "Turn Snow On");
                pauseItem.Text = snow.IsPaused ? (a ? "Resume Leaves" : "Resume Snow") : (a ? "Pause Leaves" : "Pause Snow");
                penguinItem.Text = a ? "Sweep Leaves with Penguin" : "Sweep Snow with Penguin";
                winSnowItem.Text = a ? "Leaves on Open Windows" : "Snow on Open Windows";
                clearItem.Text = a ? "Clear Accumulated Leaves" : "Clear Accumulated Snow";
                tray.Icon = a ? autumnIcon : winterIcon;
                tray.Text = a ? "FrostScreen Autumn Leaves (Click for Settings)" : "FrostScreen Desktop Snow (Click for Settings)";
            };
            syncTrayLabels();
            settings.OnThemeToggled = syncTrayLabels;

            autumnItem.Click += (s, e) =>
            {
                snow.IsAutumn = !snow.IsAutumn;
                snow.InvalidateVisual();
                syncTrayLabels();
                settings.SyncThemeUi();
            };

            toggleItem.Click += (s, e) =>
            {
                snow.SnowEnabled = !snow.SnowEnabled;
                syncTrayLabels();
            };

            pauseItem.Click += (s, e) =>
            {
                snow.IsPaused = !snow.IsPaused;
                syncTrayLabels();
            };

            blizzardItem.Click += (s, e) =>
            {
                snow.IsBlizzard = !snow.IsBlizzard;
                blizzardItem.Checked = snow.IsBlizzard;
            };

            mixShapesItem.Click += (s, e) => snow.RandomizeAllShapes();
            penguinItem.Click += (s, e) => snow.SweepWithPenguin();

            duoItem.Click += (s, e) =>
            {
                snow.PenguinDuo = !snow.PenguinDuo;
                duoItem.Checked = snow.PenguinDuo;
            };

            snowmanItem.Click += (s, e) =>
            {
                snow.ShowSnowman = !snow.ShowSnowman;
                snowmanItem.Checked = snow.ShowSnowman;
            };

            winSnowItem.Click += (s, e) =>
            {
                snow.AccumulateOnWindows = !snow.AccumulateOnWindows;
                winSnowItem.Checked = snow.AccumulateOnWindows;
                if (!snow.AccumulateOnWindows) snow.ClearAccumulation();
            };

            clearItem.Click += (s, e) => snow.ClearAccumulation();
            exitItem.Click += (s, e) => shutdownAll();

            menu.Items.Add(settingsItem);
            menu.Items.Add(new Forms.ToolStripSeparator());
            menu.Items.Add(autumnItem);
            menu.Items.Add(toggleItem);
            menu.Items.Add(pauseItem);
            menu.Items.Add(blizzardItem);
            menu.Items.Add(mixShapesItem);
            menu.Items.Add(penguinItem);
            menu.Items.Add(duoItem);
            menu.Items.Add(snowmanItem);
            menu.Items.Add(winSnowItem);
            menu.Items.Add(clearItem);
            menu.Items.Add(new Forms.ToolStripSeparator());
            menu.Items.Add(exitItem);
            tray.ContextMenuStrip = menu;

            win.Closed += (s, e) => shutdownAll();

            timer.Start();
            if (trayOnly)
            {
                tray.ShowBalloonTip(3500, snow.IsAutumn ? "FrostScreen is dropping leaves" : "FrostScreen is snowing", "Click the FrostScreen icon in your System Tray anytime for Settings.", Forms.ToolTipIcon.Info);
            }
            else
            {
                settings.Show();
            }
            app.Run(win);
        }
        
        [STAThread]
        public static void Main(string[] args)
        {
            bool trayOnly = false;
            if (args != null)
            {
                for (int i = 0; i < args.Length; i++)
                {
                    if (string.Equals(args[i], "--tray", StringComparison.OrdinalIgnoreCase))
                    {
                        trayOnly = true;
                    }
                }
            }
            Run(trayOnly);
        }
    }
}