using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Management;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Windows.Forms;

[assembly: System.Reflection.AssemblyTitle("PC Spec Viewer")]
[assembly: System.Reflection.AssemblyDescription("Local PC specification viewer")]
[assembly: System.Reflection.AssemblyCompany("PC Spec Viewer")]
[assembly: System.Reflection.AssemblyProduct("PC Spec Viewer")]
[assembly: System.Reflection.AssemblyVersion("1.0.0.0")]
[assembly: System.Reflection.AssemblyFileVersion("1.0.0.0")]

namespace PcSpecViewer
{
    internal static class Program
    {
        private const string NotAvailable = "N/A";
        private const string Redacted = "非表示（共有保護）";

        [STAThread]
        private static int Main(string[] args)
        {
            try
            {
                Report report = GetPcSpecData();
                string html = NewPcSpecHtml(report);
                string text = NewPcSpecText(report);

                if (args.Length >= 2 && string.Equals(args[0], "--export-html", StringComparison.OrdinalIgnoreCase))
                {
                    File.WriteAllText(args[1], html, new UTF8Encoding(true));
                    return 0;
                }

                if (args.Length >= 2 && string.Equals(args[0], "--export-text", StringComparison.OrdinalIgnoreCase))
                {
                    File.WriteAllText(args[1], text, new UTF8Encoding(true));
                    return 0;
                }

                if (StartLocalhostViewer(html))
                {
                    return 0;
                }

                if (OpenHtmlFallback(html))
                {
                    return 0;
                }

                if (WriteTextFallback(text))
                {
                    MessageBox.Show(
                        "ブラウザ表示に失敗しました。\nデスクトップに PC-Spec-Report.txt を作成しました。",
                        "PC Spec Viewer",
                        MessageBoxButtons.OK,
                        MessageBoxIcon.Information);
                    return 0;
                }

                return 1;
            }
            catch (Exception ex)
            {
                try
                {
                    WriteTextFallback("PC Spec Viewer\r\n予期しないエラーが発生しました。\r\n" + ex.Message + "\r\n");
                }
                catch
                {
                }

                MessageBox.Show(
                    "PC情報の表示中にエラーが発生しました。\n" + ex.Message,
                    "PC Spec Viewer",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error);
                return 1;
            }
        }

        private static Report GetPcSpecData()
        {
            Report report = new Report();
            report.GeneratedAt = DateTime.Now;
            report.PowerShellVersion = NotAvailable;
            report.Computer.Name = Safe(Environment.MachineName);
            report.Computer.User = Safe(Environment.UserName);
            report.Computer.Locale = Safe(CultureInfo.CurrentCulture.Name);
            report.Os.Locale = Safe(CultureInfo.CurrentCulture.DisplayName);

            try
            {
                ManagementObject computer = QueryFirst("SELECT * FROM Win32_ComputerSystem");
                if (computer != null)
                {
                    report.Computer.Manufacturer = Safe(computer["Manufacturer"]);
                    report.Computer.Model = Safe(computer["Model"]);
                    report.Computer.SystemType = Safe(computer["SystemType"]);
                }
            }
            catch (Exception ex)
            {
                report.CollectionErrors.Add("PC基本情報: " + ex.Message);
            }

            try
            {
                ManagementObject os = QueryFirst("SELECT * FROM Win32_OperatingSystem");
                if (os != null)
                {
                    report.Os.Caption = Safe(os["Caption"]);
                    report.Os.Version = Safe(os["Version"]);
                    report.Os.BuildNumber = Safe(os["BuildNumber"]);
                    report.Os.Architecture = Safe(os["OSArchitecture"]);
                    report.Os.InstallDate = FormatWmiDate(os["InstallDate"]);
                    report.Os.LastBootUpTime = FormatWmiDate(os["LastBootUpTime"]);
                    report.Os.SystemDrive = Safe(os["SystemDrive"]);

                    DateTime? boot = ParseWmiDate(os["LastBootUpTime"]);
                    if (boot.HasValue)
                    {
                        report.Os.Uptime = FormatTimeSpan(DateTime.Now - boot.Value);
                    }

                    double totalBytes = ToDouble(os["TotalVisibleMemorySize"]) * 1024.0;
                    double freeBytes = ToDouble(os["FreePhysicalMemory"]) * 1024.0;
                    double usedBytes = Math.Max(0.0, totalBytes - freeBytes);
                    report.Memory.TotalBytes = totalBytes;
                    report.Memory.FreeBytes = freeBytes;
                    report.Memory.UsedBytes = usedBytes;
                    report.Memory.Total = ReadableSize(totalBytes);
                    report.Memory.Free = ReadableSize(freeBytes);
                    report.Memory.Used = ReadableSize(usedBytes);
                    report.Memory.UsedPercent = SafePercent(usedBytes, totalBytes);
                }
            }
            catch (Exception ex)
            {
                report.CollectionErrors.Add("OS・メモリ情報: " + ex.Message);
            }

            try
            {
                ManagementObject cpu = QueryFirst("SELECT * FROM Win32_Processor");
                if (cpu != null)
                {
                    report.Cpu.Name = Safe(cpu["Name"]);
                    report.Cpu.Manufacturer = Safe(cpu["Manufacturer"]);
                    report.Cpu.Cores = Safe(cpu["NumberOfCores"]);
                    report.Cpu.LogicalProcessors = Safe(cpu["NumberOfLogicalProcessors"]);
                    report.Cpu.MaxClockMhz = Safe(cpu["MaxClockSpeed"]);
                }
            }
            catch (Exception ex)
            {
                report.CollectionErrors.Add("CPU情報: " + ex.Message);
            }

            try
            {
                foreach (ManagementObject module in Query("SELECT * FROM Win32_PhysicalMemory"))
                {
                    MemoryModuleInfo item = new MemoryModuleInfo();
                    item.Bank = Safe(module["BankLabel"]);
                    item.Slot = Safe(module["DeviceLocator"]);
                    item.Capacity = ReadableSize(ToDouble(module["Capacity"]));
                    item.SpeedMhz = Safe(module["Speed"]);
                    item.Manufacturer = Safe(module["Manufacturer"]);
                    item.PartNumber = Safe(module["PartNumber"]);
                    report.MemoryModules.Add(item);
                }

                if (report.MemoryModules.Count > 0)
                {
                    report.Memory.SlotSummary = report.MemoryModules.Count.ToString(CultureInfo.InvariantCulture) + "枚";
                }
            }
            catch (Exception ex)
            {
                report.CollectionErrors.Add("メモリスロット情報: " + ex.Message);
            }

            try
            {
                foreach (ManagementObject disk in Query("SELECT * FROM Win32_LogicalDisk WHERE DriveType=3"))
                {
                    double total = ToDouble(disk["Size"]);
                    double free = ToDouble(disk["FreeSpace"]);
                    double used = Math.Max(0.0, total - free);

                    DiskInfo item = new DiskInfo();
                    item.DriveLetter = Safe(disk["DeviceID"]);
                    item.Label = Safe(disk["VolumeName"]);
                    item.FileSystem = Safe(disk["FileSystem"]);
                    item.TotalBytes = total;
                    item.FreeBytes = free;
                    item.UsedBytes = used;
                    item.Total = ReadableSize(total);
                    item.Free = ReadableSize(free);
                    item.Used = ReadableSize(used);
                    item.UsedPercent = SafePercent(used, total);
                    report.Disks.Add(item);
                }
            }
            catch (Exception ex)
            {
                report.CollectionErrors.Add("ディスク情報: " + ex.Message);
            }

            try
            {
                foreach (ManagementObject drive in Query("SELECT * FROM Win32_DiskDrive"))
                {
                    PhysicalDiskInfo item = new PhysicalDiskInfo();
                    item.Model = Safe(drive["Model"]);
                    item.InterfaceType = Safe(drive["InterfaceType"]);
                    item.MediaType = Safe(drive["MediaType"]);
                    item.Size = ReadableSize(ToDouble(drive["Size"]));
                    report.PhysicalDisks.Add(item);
                }
            }
            catch (Exception ex)
            {
                report.CollectionErrors.Add("物理ディスク情報: " + ex.Message);
            }

            try
            {
                List<string> resolutions = new List<string>();
                foreach (ManagementObject gpu in Query("SELECT * FROM Win32_VideoController"))
                {
                    string resolution = NotAvailable;
                    if (gpu["CurrentHorizontalResolution"] != null && gpu["CurrentVerticalResolution"] != null)
                    {
                        resolution = Safe(gpu["CurrentHorizontalResolution"]) + " x " + Safe(gpu["CurrentVerticalResolution"]);
                        if (!resolutions.Contains(resolution))
                        {
                            resolutions.Add(resolution);
                        }
                    }

                    GpuInfo item = new GpuInfo();
                    item.Name = Safe(gpu["Name"]);
                    item.Manufacturer = Safe(gpu["AdapterCompatibility"]);
                    item.DriverVersion = Safe(gpu["DriverVersion"]);
                    item.VideoMemory = ReadableSize(ToDouble(gpu["AdapterRAM"]));
                    item.Resolution = resolution;
                    report.Gpus.Add(item);
                }

                if (resolutions.Count > 0)
                {
                    report.Display.Resolution = string.Join(", ", resolutions.ToArray());
                }
            }
            catch (Exception ex)
            {
                report.CollectionErrors.Add("GPU・ディスプレイ情報: " + ex.Message);
            }

            try
            {
                foreach (ManagementObject net in Query("SELECT * FROM Win32_NetworkAdapterConfiguration WHERE IPEnabled=True"))
                {
                    string[] addresses = ToStringArray(net["IPAddress"]);
                    List<string> ipv4 = new List<string>();
                    List<string> ipv6 = new List<string>();
                    foreach (string address in addresses)
                    {
                        if (address.IndexOf(':') >= 0)
                        {
                            ipv6.Add(address);
                        }
                        else if (!address.StartsWith("169.254.", StringComparison.OrdinalIgnoreCase))
                        {
                            ipv4.Add(address);
                        }
                    }

                    NetworkInfo item = new NetworkInfo();
                    item.Description = Safe(net["Description"]);
                    item.IPv4 = Safe(ipv4.ToArray());
                    item.IPv6 = Safe(ipv6.ToArray());
                    item.Gateway = Safe(net["DefaultIPGateway"]);
                    item.Dns = Safe(net["DNSServerSearchOrder"]);
                    item.MacAddress = Safe(net["MACAddress"]);
                    item.DhcpEnabled = Safe(net["DHCPEnabled"]);
                    report.Network.Add(item);
                }
            }
            catch (Exception ex)
            {
                report.CollectionErrors.Add("ネットワーク情報: " + ex.Message);
            }

            try
            {
                ManagementObject battery = QueryFirst("SELECT * FROM Win32_Battery");
                if (battery != null)
                {
                    string charge = Safe(battery["EstimatedChargeRemaining"]);
                    string status = BatteryStatusText(battery["BatteryStatus"]);
                    report.Battery.Present = true;
                    report.Battery.ChargePercent = charge;
                    report.Battery.Status = status;
                    report.Battery.Summary = charge + "% - " + status;
                }
            }
            catch
            {
                report.Battery.Summary = "検出されませんでした";
            }

            try
            {
                ManagementObject bios = QueryFirst("SELECT * FROM Win32_BIOS");
                if (bios != null)
                {
                    report.Bios.Manufacturer = Safe(bios["Manufacturer"]);
                    report.Bios.Version = Safe(bios["SMBIOSBIOSVersion"]);
                    if (report.Bios.Version == NotAvailable)
                    {
                        report.Bios.Version = Safe(bios["BIOSVersion"]);
                    }
                    report.Bios.ReleaseDate = FormatWmiDate(bios["ReleaseDate"]);
                    report.Bios.SerialNumber = "標準では非表示";
                }
            }
            catch (Exception ex)
            {
                report.CollectionErrors.Add("BIOS情報: " + ex.Message);
            }

            return ProtectForPublic(report);
        }

        private static Report ProtectForPublic(Report report)
        {
            report.Computer.Name = PublicSafeName(report.Computer.Name);
            report.Computer.User = PublicSafeName(report.Computer.User);

            foreach (DiskInfo disk in report.Disks)
            {
                if (Safe(disk.Label) != NotAvailable)
                {
                    disk.Label = Redacted;
                }
            }

            foreach (NetworkInfo net in report.Network)
            {
                net.IPv4 = PublicSafeIp(net.IPv4);
                net.IPv6 = PublicSafeIp(net.IPv6);
                net.Gateway = PublicSafeIp(net.Gateway);
                net.Dns = PublicSafeIp(net.Dns);
                net.MacAddress = Redacted;
            }

            report.Bios.SerialNumber = "標準では非表示";
            return report;
        }

        private static bool StartLocalhostViewer(string html)
        {
            HttpListener listener = null;
            try
            {
                int port = GetFreePort();
                if (port <= 0)
                {
                    return false;
                }

                string url = "http://localhost:" + port.ToString(CultureInfo.InvariantCulture) + "/";
                listener = new HttpListener();
                listener.Prefixes.Add(url);
                listener.Start();

                Process.Start(url);

                IAsyncResult result = listener.BeginGetContext(null, null);
                if (!result.AsyncWaitHandle.WaitOne(TimeSpan.FromSeconds(180)))
                {
                    return false;
                }

                HttpListenerContext context = listener.EndGetContext(result);
                SendHtmlResponse(context, html);
                Thread.Sleep(5000);
                return true;
            }
            catch
            {
                return false;
            }
            finally
            {
                if (listener != null)
                {
                    try
                    {
                        if (listener.IsListening)
                        {
                            listener.Stop();
                        }
                    }
                    catch
                    {
                    }
                    try
                    {
                        listener.Close();
                    }
                    catch
                    {
                    }
                }
            }
        }

        private static void SendHtmlResponse(HttpListenerContext context, string html)
        {
            byte[] bytes = Encoding.UTF8.GetBytes(html);
            HttpListenerResponse response = context.Response;
            response.StatusCode = 200;
            response.ContentType = "text/html; charset=utf-8";
            response.ContentEncoding = Encoding.UTF8;
            response.ContentLength64 = bytes.Length;
            response.Headers["Cache-Control"] = "no-store";
            response.OutputStream.Write(bytes, 0, bytes.Length);
            response.OutputStream.Close();
            response.Close();
        }

        private static bool OpenHtmlFallback(string html)
        {
            try
            {
                string path = Path.Combine(GetDesktopPath(), "PC-Spec-Report.html");
                File.WriteAllText(path, html, new UTF8Encoding(true));
                Process.Start(path);
                return true;
            }
            catch
            {
                return false;
            }
        }

        private static bool WriteTextFallback(string text)
        {
            try
            {
                string path = Path.Combine(GetDesktopPath(), "PC-Spec-Report.txt");
                File.WriteAllText(path, text, new UTF8Encoding(true));
                return true;
            }
            catch
            {
                return false;
            }
        }

        private static string GetDesktopPath()
        {
            string desktop = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
            if (string.IsNullOrWhiteSpace(desktop))
            {
                desktop = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Desktop");
            }

            if (!Directory.Exists(desktop))
            {
                Directory.CreateDirectory(desktop);
            }

            return desktop;
        }

        private static int GetFreePort()
        {
            List<int> candidates = new List<int>(new int[] { 8765, 8766, 8767, 8877, 9001 });
            for (int port = 49152; port <= 49200; port++)
            {
                candidates.Add(port);
            }

            foreach (int port in candidates)
            {
                TcpListener tcp = null;
                try
                {
                    tcp = new TcpListener(IPAddress.Loopback, port);
                    tcp.Start();
                    tcp.Stop();
                    return port;
                }
                catch
                {
                    if (tcp != null)
                    {
                        try
                        {
                            tcp.Stop();
                        }
                        catch
                        {
                        }
                    }
                }
            }

            return -1;
        }

        private static string NewPcSpecHtml(Report report)
        {
            string generatedAt = Html(report.GeneratedAt.ToString("yyyy-MM-dd HH:mm:ss"));
            string deviceName = Html(report.Computer.Name);
            string osCaption = Html(report.Os.Caption);
            string osVersion = Html("バージョン " + Safe(report.Os.Version) + " / ビルド " + Safe(report.Os.BuildNumber));
            string status = Html(GetOverallStatus(report));
            string cpuName = Html(report.Cpu.Name);
            string cpuSpec = Html(Safe(report.Cpu.Cores) + "コア / " + Safe(report.Cpu.LogicalProcessors) + "スレッド");
            string memoryTotal = Html(report.Memory.Total);
            string memoryUsed = Html("使用中 " + Safe(report.Memory.Used) + " (" + report.Memory.UsedPercent.ToString(CultureInfo.InvariantCulture) + "%)");
            int memoryPercent = report.Memory.UsedPercent;

            DiskInfo systemDisk = FindSystemDisk(report);
            string diskTitle = NotAvailable;
            string diskSub = NotAvailable;
            int diskPercent = 0;
            if (systemDisk != null)
            {
                diskTitle = Html(Safe(systemDisk.DriveLetter) + " " + Safe(systemDisk.Total));
                diskSub = Html("空き " + Safe(systemDisk.Free) + " / 使用率 " + systemDisk.UsedPercent.ToString(CultureInfo.InvariantCulture) + "%");
                diskPercent = systemDisk.UsedPercent;
            }

            string gpuTitle = NotAvailable;
            string gpuSub = NotAvailable;
            if (report.Gpus.Count > 0)
            {
                gpuTitle = Html(report.Gpus[0].Name);
                gpuSub = Html("ドライバー " + Safe(report.Gpus[0].DriverVersion));
            }

            string networkTitle = NotAvailable;
            string networkSub = NotAvailable;
            if (report.Network.Count > 0)
            {
                networkTitle = Html(report.Network[0].Description);
                networkSub = Html("IPv4 " + Safe(report.Network[0].IPv4));
            }

            string displayResolution = Html(report.Display.Resolution);
            string batterySummary = Html(report.Battery.Summary);

            string osRows = NewTableRows(new Row[] {
                R("Windows", report.Os.Caption),
                R("バージョン", report.Os.Version),
                R("ビルド番号", report.Os.BuildNumber),
                R("アーキテクチャ", report.Os.Architecture),
                R("インストール日時", report.Os.InstallDate),
                R("最終起動日時", report.Os.LastBootUpTime),
                R("稼働時間", report.Os.Uptime),
                R("システムドライブ", report.Os.SystemDrive),
                R("ロケール", report.Os.Locale)
            });

            string computerRows = NewTableRows(new Row[] {
                R("PC名", report.Computer.Name),
                R("ユーザー名", report.Computer.User),
                R("メーカー", report.Computer.Manufacturer),
                R("モデル", report.Computer.Model),
                R("システム種別", report.Computer.SystemType),
                R("システムロケール", report.Computer.Locale)
            });

            string cpuRows = NewTableRows(new Row[] {
                R("名前", report.Cpu.Name),
                R("メーカー", report.Cpu.Manufacturer),
                R("物理コア数", report.Cpu.Cores),
                R("論理プロセッサ数", report.Cpu.LogicalProcessors),
                R("最大クロック", Safe(report.Cpu.MaxClockMhz) + " MHz")
            });

            string memoryRows = NewTableRows(new Row[] {
                R("合計", report.Memory.Total),
                R("使用中", report.Memory.Used),
                R("空き", report.Memory.Free),
                R("使用率", report.Memory.UsedPercent.ToString(CultureInfo.InvariantCulture) + "%"),
                R("スロット", report.Memory.SlotSummary)
            });

            StringBuilder memoryModuleRows = new StringBuilder();
            foreach (MemoryModuleInfo module in report.MemoryModules)
            {
                memoryModuleRows.Append("<tr><td>").Append(Html(module.Slot)).Append("</td><td>")
                    .Append(Html(module.Capacity)).Append("</td><td>")
                    .Append(Html(module.SpeedMhz)).Append("</td><td>")
                    .Append(Html(module.Manufacturer)).Append("</td><td>")
                    .Append(Html(module.PartNumber)).AppendLine("</td></tr>");
            }
            if (memoryModuleRows.Length == 0)
            {
                memoryModuleRows.AppendLine("<tr><td colspan=\"5\">N/A</td></tr>");
            }

            StringBuilder diskRows = new StringBuilder();
            foreach (DiskInfo disk in report.Disks)
            {
                diskRows.Append("<tr><td>").Append(Html(disk.DriveLetter)).Append("</td><td>")
                    .Append(Html(disk.Label)).Append("</td><td>")
                    .Append(Html(disk.FileSystem)).Append("</td><td>")
                    .Append(Html(disk.Total)).Append("</td><td>")
                    .Append(Html(disk.Free)).Append("</td><td><div class=\"mini-bar\"><span style=\"width:")
                    .Append(disk.UsedPercent.ToString(CultureInfo.InvariantCulture)).Append("%\"></span></div>")
                    .Append(disk.UsedPercent.ToString(CultureInfo.InvariantCulture)).AppendLine("%</td></tr>");
            }
            if (diskRows.Length == 0)
            {
                diskRows.AppendLine("<tr><td colspan=\"6\">N/A</td></tr>");
            }

            StringBuilder physicalDiskRows = new StringBuilder();
            foreach (PhysicalDiskInfo drive in report.PhysicalDisks)
            {
                physicalDiskRows.Append("<tr><td>").Append(Html(drive.Model)).Append("</td><td>")
                    .Append(Html(drive.InterfaceType)).Append("</td><td>")
                    .Append(Html(drive.MediaType)).Append("</td><td>")
                    .Append(Html(drive.Size)).AppendLine("</td></tr>");
            }
            if (physicalDiskRows.Length == 0)
            {
                physicalDiskRows.AppendLine("<tr><td colspan=\"4\">N/A</td></tr>");
            }

            StringBuilder gpuRows = new StringBuilder();
            foreach (GpuInfo gpu in report.Gpus)
            {
                gpuRows.Append("<tr><td>").Append(Html(gpu.Name)).Append("</td><td>")
                    .Append(Html(gpu.Manufacturer)).Append("</td><td>")
                    .Append(Html(gpu.DriverVersion)).Append("</td><td>")
                    .Append(Html(gpu.VideoMemory)).Append("</td><td>")
                    .Append(Html(gpu.Resolution)).AppendLine("</td></tr>");
            }
            if (gpuRows.Length == 0)
            {
                gpuRows.AppendLine("<tr><td colspan=\"5\">N/A</td></tr>");
            }

            StringBuilder networkRows = new StringBuilder();
            foreach (NetworkInfo net in report.Network)
            {
                networkRows.Append("<tr><td>").Append(Html(net.Description)).Append("</td><td>")
                    .Append(Html(net.IPv4)).Append("</td><td>")
                    .Append(Html(net.Gateway)).Append("</td><td>")
                    .Append(Html(net.Dns)).Append("</td><td>")
                    .Append(Html(net.MacAddress)).Append("</td><td>")
                    .Append(Html(net.DhcpEnabled)).AppendLine("</td></tr>");
            }
            if (networkRows.Length == 0)
            {
                networkRows.AppendLine("<tr><td colspan=\"6\">N/A</td></tr>");
            }

            string batteryRows = NewTableRows(new Row[] {
                R("バッテリー", report.Battery.Summary),
                R("残量", report.Battery.ChargePercent),
                R("状態", report.Battery.Status)
            });

            string biosRows = NewTableRows(new Row[] {
                R("メーカー", report.Bios.Manufacturer),
                R("バージョン", report.Bios.Version),
                R("リリース日", report.Bios.ReleaseDate),
                R("シリアル番号", report.Bios.SerialNumber)
            });

            StringBuilder errorRows = new StringBuilder();
            if (report.CollectionErrors.Count == 0)
            {
                errorRows.AppendLine("<li>取得エラーはありません。</li>");
            }
            else
            {
                foreach (string error in report.CollectionErrors)
                {
                    errorRows.Append("<li>").Append(Html(error)).AppendLine("</li>");
                }
            }

            StringBuilder sb = new StringBuilder();
            sb.Append(@"<!DOCTYPE html>
<html lang=""ja"">
<head>
<meta charset=""UTF-8"">
<meta name=""viewport"" content=""width=device-width, initial-scale=1.0"">
<title>PC Spec Viewer</title>
<style>
:root { color-scheme: dark; --bg0:#07090d; --bg1:#10131a; --panel:rgba(255,255,255,0.09); --line:rgba(255,255,255,0.15); --text:#f5f7fb; --muted:#b7c0d6; --accent:#78b4ff; --accent2:#50e3c2; --warn:#ffd166; }
* { box-sizing: border-box; }
body { margin:0; font-family:""Segoe UI"",""Yu Gothic UI"",""Meiryo"",sans-serif; background:radial-gradient(circle at 18% 0%,rgba(80,227,194,0.22),transparent 34%),radial-gradient(circle at 82% 8%,rgba(120,180,255,0.24),transparent 32%),linear-gradient(145deg,#263859,#10131a 52%,#07090d); color:var(--text); min-height:100vh; }
.container { max-width:1180px; margin:0 auto; padding:32px; }
.hero { border-radius:24px; padding:30px; background:linear-gradient(135deg,rgba(255,255,255,0.13),rgba(255,255,255,0.06)); border:1px solid var(--line); box-shadow:0 20px 60px rgba(0,0,0,0.35); backdrop-filter:blur(12px); }
.hero-top { display:flex; justify-content:space-between; gap:20px; align-items:flex-start; flex-wrap:wrap; }
h1 { margin:0; font-size:42px; line-height:1.1; letter-spacing:0; }
.subtitle { margin:10px 0 0; color:var(--muted); font-size:18px; }
.hero-meta { display:grid; gap:8px; color:var(--muted); min-width:260px; }
.badge { display:inline-flex; align-items:center; width:fit-content; padding:6px 11px; border-radius:999px; background:rgba(120,180,255,0.18); border:1px solid rgba(120,180,255,0.32); color:#dcecff; font-weight:700; font-size:13px; }
.badge.warn { color:#fff2c2; background:rgba(255,209,102,0.16); border-color:rgba(255,209,102,0.35); }
.grid { display:grid; grid-template-columns:repeat(auto-fit,minmax(230px,1fr)); gap:18px; margin-top:22px; }
.card { border-radius:20px; padding:20px; background:var(--panel); border:1px solid var(--line); min-height:150px; overflow:hidden; }
.card-label { color:var(--muted); font-size:13px; text-transform:uppercase; letter-spacing:0; display:flex; align-items:center; gap:8px; }
.icon { width:22px; height:22px; border-radius:8px; display:inline-block; background:linear-gradient(135deg,var(--accent),var(--accent2)); box-shadow:0 8px 20px rgba(80,227,194,0.2); flex:0 0 auto; }
.value { font-size:27px; line-height:1.18; font-weight:800; margin-top:14px; overflow-wrap:anywhere; }
.subvalue { color:var(--muted); margin-top:10px; line-height:1.45; overflow-wrap:anywhere; }
.section { margin-top:28px; }
.section h2 { margin:0 0 14px; font-size:22px; letter-spacing:0; }
.overview { display:grid; grid-template-columns:repeat(auto-fit,minmax(280px,1fr)); gap:18px; }
.meter { background:rgba(0,0,0,0.22); border:1px solid rgba(255,255,255,0.12); height:14px; border-radius:999px; overflow:hidden; margin-top:16px; }
.meter span,.mini-bar span { display:block; height:100%; border-radius:inherit; background:linear-gradient(90deg,var(--accent2),var(--accent)); }
.mini-bar { width:150px; max-width:100%; display:inline-block; vertical-align:middle; margin-right:8px; height:8px; border-radius:999px; background:rgba(255,255,255,0.12); overflow:hidden; }
details { border:1px solid var(--line); border-radius:16px; background:rgba(255,255,255,0.07); margin-top:12px; overflow:hidden; }
summary { cursor:pointer; padding:16px 18px; font-weight:800; }
.detail-body { padding:0 18px 18px; }
table { width:100%; border-collapse:collapse; overflow:hidden; }
th,td { border-top:1px solid rgba(255,255,255,0.1); padding:11px 10px; text-align:left; vertical-align:top; line-height:1.45; overflow-wrap:anywhere; }
th { width:220px; color:#dbe7ff; font-weight:700; }
td { color:#eef3ff; }
.notice { border-radius:18px; padding:18px; border:1px solid rgba(255,209,102,0.32); background:rgba(255,209,102,0.11); color:#fff6d8; }
.notice p { margin:8px 0 0; line-height:1.65; }
ul { margin:8px 0 0; padding-left:22px; color:var(--muted); }
@media (max-width:680px) { .container{padding:18px;} .hero{padding:22px;border-radius:20px;} h1{font-size:32px;} .value{font-size:23px;} th,td{display:block;width:100%;} td{padding-top:0;} }
</style>
</head>
<body><main class=""container"">
<section class=""hero""><div class=""hero-top""><div><h1>PC Spec Viewer</h1><p class=""subtitle"">公開向け・共有保護済みPCスペック診断レポート</p></div><div class=""hero-meta"">");
            sb.Append("<span class=\"badge\">").Append(status).Append("</span>");
            sb.Append("<span>作成日時: ").Append(generatedAt).Append("</span>");
            sb.Append("<span>PC名: ").Append(deviceName).Append("</span>");
            sb.Append("<span>").Append(osCaption).Append("</span>");
            sb.Append("<span>").Append(osVersion).Append("</span>");
            sb.Append(@"</div></div></section>
<section class=""grid"" aria-label=""概要カード"">");
            AddCard(sb, "OS", osCaption, osVersion);
            AddCard(sb, "CPU", cpuName, cpuSpec);
            AddCard(sb, "メモリ", memoryTotal, memoryUsed);
            AddCard(sb, "ディスク", diskTitle, diskSub);
            AddCard(sb, "GPU", gpuTitle, gpuSub);
            AddCard(sb, "ネットワーク", networkTitle, networkSub);
            sb.Append(@"</section>
<section class=""section""><h2>使用状況</h2><div class=""overview"">");
            AddMeterCard(sb, "メモリ使用率", memoryPercent, memoryUsed);
            AddMeterCard(sb, "システムディスク使用率", diskPercent, diskSub);
            AddCard(sb, "ディスプレイ / バッテリー", displayResolution, "バッテリー: " + batterySummary);
            sb.Append(@"</div></section>
<section class=""section""><h2>詳細情報</h2>");
            AddDetails(sb, "基本情報と共有時の注意", "<p><span class=\"badge warn\">共有保護</span> PC名、ユーザー名、ローカルIPアドレス、MACアドレス、ディスクラベルは標準でマスクしています。</p><table>" + computerRows + "</table>", true);
            AddDetails(sb, "OS詳細", "<table>" + osRows + "</table>", false);
            AddDetails(sb, "CPU詳細", "<table>" + cpuRows + "</table>", false);
            AddDetails(sb, "メモリ詳細", "<table>" + memoryRows + "</table><table><tr><th>スロット</th><th>容量</th><th>速度 MHz</th><th>メーカー</th><th>型番</th></tr>" + memoryModuleRows.ToString() + "</table>", false);
            AddDetails(sb, "ディスク詳細", "<table><tr><th>ドライブ</th><th>ラベル</th><th>ファイルシステム</th><th>合計</th><th>空き</th><th>使用率</th></tr>" + diskRows.ToString() + "</table><table><tr><th>物理ディスク</th><th>接続方式</th><th>メディア種別</th><th>容量</th></tr>" + physicalDiskRows.ToString() + "</table>", false);
            AddDetails(sb, "GPU詳細", "<table><tr><th>名前</th><th>メーカー</th><th>ドライバー</th><th>ビデオメモリ</th><th>解像度</th></tr>" + gpuRows.ToString() + "</table>", false);
            AddDetails(sb, "ネットワーク詳細", "<table><tr><th>アダプター</th><th>IPv4</th><th>ゲートウェイ</th><th>DNS</th><th>MACアドレス</th><th>DHCP</th></tr>" + networkRows.ToString() + "</table>", false);
            AddDetails(sb, "バッテリー詳細", "<table>" + batteryRows + "</table>", false);
            AddDetails(sb, "BIOS / UEFI詳細", "<table>" + biosRows + "</table>", false);
            AddDetails(sb, "取得メモ", "<ul>" + errorRows.ToString() + "</ul>", false);
            sb.Append(@"</section>
<section class=""section notice""><strong>プライバシーについて:</strong>
<p>このレポートはこのPC内で生成されています。外部サーバーへの送信は行っていません。</p>
<p>不特定多数へ共有される可能性を考慮し、PC名、ユーザー名、IPアドレス、MACアドレス、シリアル番号、ディスクラベルは標準で非表示または一部マスクしています。</p>
<p>それでも環境情報や機種情報は含まれます。スクリーンショットやファイルを共有する前に内容を確認してください。</p>
</section></main></body></html>");
            return sb.ToString();
        }

        private static string NewPcSpecText(Report report)
        {
            StringBuilder builder = new StringBuilder();
            builder.AppendLine("PC Spec Viewer");
            builder.AppendLine("公開向け・共有保護済みPCスペック診断レポート");
            builder.AppendLine("作成日時: " + report.GeneratedAt.ToString("yyyy-MM-dd HH:mm:ss"));
            builder.AppendLine();
            builder.AppendLine("プライバシーについて:");
            builder.AppendLine("このレポートはこのPC内で生成されています。外部サーバーへの送信は行っていません。");
            builder.AppendLine("PC名、ユーザー名、IPアドレス、MACアドレス、シリアル番号、ディスクラベルは標準で非表示または一部マスクしています。");
            builder.AppendLine("それでも環境情報や機種情報は含まれます。共有する前に内容を確認してください。");
            builder.AppendLine();

            builder.AppendLine("[PC基本情報]");
            builder.AppendLine("PC名: " + Safe(report.Computer.Name));
            builder.AppendLine("ユーザー名: " + Safe(report.Computer.User));
            builder.AppendLine("メーカー: " + Safe(report.Computer.Manufacturer));
            builder.AppendLine("モデル: " + Safe(report.Computer.Model));
            builder.AppendLine();

            builder.AppendLine("[OS]");
            builder.AppendLine("Windows: " + Safe(report.Os.Caption));
            builder.AppendLine("バージョン: " + Safe(report.Os.Version));
            builder.AppendLine("ビルド: " + Safe(report.Os.BuildNumber));
            builder.AppendLine("アーキテクチャ: " + Safe(report.Os.Architecture));
            builder.AppendLine("最終起動: " + Safe(report.Os.LastBootUpTime));
            builder.AppendLine("稼働時間: " + Safe(report.Os.Uptime));
            builder.AppendLine();

            builder.AppendLine("[CPU]");
            builder.AppendLine("名前: " + Safe(report.Cpu.Name));
            builder.AppendLine("コア / スレッド: " + Safe(report.Cpu.Cores) + " / " + Safe(report.Cpu.LogicalProcessors));
            builder.AppendLine("最大クロック: " + Safe(report.Cpu.MaxClockMhz) + " MHz");
            builder.AppendLine();

            builder.AppendLine("[メモリ]");
            builder.AppendLine("合計: " + Safe(report.Memory.Total));
            builder.AppendLine("使用中: " + Safe(report.Memory.Used) + " (" + report.Memory.UsedPercent.ToString(CultureInfo.InvariantCulture) + "%)");
            builder.AppendLine("空き: " + Safe(report.Memory.Free));
            foreach (MemoryModuleInfo module in report.MemoryModules)
            {
                builder.AppendLine("スロット: " + Safe(module.Slot) + ", 容量: " + Safe(module.Capacity) + ", 速度: " + Safe(module.SpeedMhz) + " MHz, メーカー: " + Safe(module.Manufacturer));
            }
            builder.AppendLine();

            builder.AppendLine("[ディスク]");
            foreach (DiskInfo disk in report.Disks)
            {
                builder.AppendLine(Safe(disk.DriveLetter) + " 合計: " + Safe(disk.Total) + ", 空き: " + Safe(disk.Free) + ", 使用率: " + disk.UsedPercent.ToString(CultureInfo.InvariantCulture) + "%");
            }
            foreach (PhysicalDiskInfo drive in report.PhysicalDisks)
            {
                builder.AppendLine("物理ディスク: " + Safe(drive.Model) + ", 接続方式: " + Safe(drive.InterfaceType) + ", メディア: " + Safe(drive.MediaType) + ", 容量: " + Safe(drive.Size));
            }
            builder.AppendLine();

            builder.AppendLine("[GPU]");
            foreach (GpuInfo gpu in report.Gpus)
            {
                builder.AppendLine(Safe(gpu.Name) + ", ドライバー: " + Safe(gpu.DriverVersion) + ", ビデオメモリ: " + Safe(gpu.VideoMemory) + ", 解像度: " + Safe(gpu.Resolution));
            }
            builder.AppendLine();

            builder.AppendLine("[ネットワーク]");
            foreach (NetworkInfo net in report.Network)
            {
                builder.AppendLine("アダプター: " + Safe(net.Description));
                builder.AppendLine("IPv4: " + Safe(net.IPv4));
                builder.AppendLine("ゲートウェイ: " + Safe(net.Gateway));
                builder.AppendLine("DNS: " + Safe(net.Dns));
                builder.AppendLine("MACアドレス: " + Safe(net.MacAddress));
            }
            builder.AppendLine();

            builder.AppendLine("[バッテリー]");
            builder.AppendLine("概要: " + Safe(report.Battery.Summary));
            builder.AppendLine();

            builder.AppendLine("[BIOS / UEFI]");
            builder.AppendLine("メーカー: " + Safe(report.Bios.Manufacturer));
            builder.AppendLine("バージョン: " + Safe(report.Bios.Version));
            builder.AppendLine("リリース日: " + Safe(report.Bios.ReleaseDate));
            builder.AppendLine("シリアル番号: " + Safe(report.Bios.SerialNumber));
            builder.AppendLine();

            builder.AppendLine("[取得メモ]");
            if (report.CollectionErrors.Count == 0)
            {
                builder.AppendLine("取得エラーはありません。");
            }
            else
            {
                foreach (string error in report.CollectionErrors)
                {
                    builder.AppendLine("- " + error);
                }
            }

            return builder.ToString();
        }

        private static void AddCard(StringBuilder sb, string label, string value, string subvalue)
        {
            sb.Append("<article class=\"card\"><div class=\"card-label\"><span class=\"icon\"></span>")
                .Append(Html(label)).Append("</div><div class=\"value\">")
                .Append(value).Append("</div><div class=\"subvalue\">")
                .Append(subvalue).Append("</div></article>");
        }

        private static void AddMeterCard(StringBuilder sb, string label, int percent, string subvalue)
        {
            sb.Append("<article class=\"card\"><div class=\"card-label\"><span class=\"icon\"></span>")
                .Append(Html(label)).Append("</div><div class=\"value\">")
                .Append(percent.ToString(CultureInfo.InvariantCulture)).Append("%</div><div class=\"meter\"><span style=\"width:")
                .Append(percent.ToString(CultureInfo.InvariantCulture)).Append("%\"></span></div><div class=\"subvalue\">")
                .Append(subvalue).Append("</div></article>");
        }

        private static void AddDetails(StringBuilder sb, string title, string body, bool open)
        {
            sb.Append("<details");
            if (open)
            {
                sb.Append(" open");
            }
            sb.Append("><summary>").Append(Html(title)).Append("</summary><div class=\"detail-body\">")
                .Append(body).Append("</div></details>");
        }

        private static Row R(string key, string value)
        {
            Row row = new Row();
            row.Key = key;
            row.Value = value;
            return row;
        }

        private static string NewTableRows(Row[] values)
        {
            StringBuilder rows = new StringBuilder();
            foreach (Row row in values)
            {
                rows.Append("<tr><th>").Append(Html(row.Key)).Append("</th><td>")
                    .Append(Html(row.Value)).AppendLine("</td></tr>");
            }

            if (rows.Length == 0)
            {
                return "<tr><td colspan=\"2\">N/A</td></tr>";
            }

            return rows.ToString();
        }

        private static DiskInfo FindSystemDisk(Report report)
        {
            foreach (DiskInfo disk in report.Disks)
            {
                if (string.Equals(disk.DriveLetter, "C:", StringComparison.OrdinalIgnoreCase))
                {
                    return disk;
                }
            }

            if (report.Disks.Count > 0)
            {
                return report.Disks[0];
            }

            return null;
        }

        private static string GetOverallStatus(Report report)
        {
            double memoryGb = report.Memory.TotalBytes / (1024.0 * 1024.0 * 1024.0);
            DiskInfo disk = FindSystemDisk(report);
            double freeGb = disk == null ? 0.0 : disk.FreeBytes / (1024.0 * 1024.0 * 1024.0);

            if (memoryGb >= 16.0 && freeGb >= 100.0)
            {
                return "快適";
            }

            if (memoryGb >= 8.0 && freeGb >= 30.0)
            {
                return "標準";
            }

            return "確認推奨";
        }

        private static string Html(object value)
        {
            return WebUtility.HtmlEncode(Safe(value));
        }

        private static string Safe(object value)
        {
            if (value == null)
            {
                return NotAvailable;
            }

            if (value is Array)
            {
                List<string> items = new List<string>();
                foreach (object item in (Array)value)
                {
                    string text = Safe(item);
                    if (text != NotAvailable)
                    {
                        items.Add(text);
                    }
                }

                if (items.Count == 0)
                {
                    return NotAvailable;
                }

                return string.Join(", ", items.ToArray());
            }

            string result = Convert.ToString(value, CultureInfo.InvariantCulture);
            if (string.IsNullOrWhiteSpace(result))
            {
                return NotAvailable;
            }

            return result.Trim();
        }

        private static string PublicSafeName(object value)
        {
            string text = Safe(value);
            if (text == NotAvailable)
            {
                return NotAvailable;
            }

            return Redacted;
        }

        private static string PublicSafeIp(object value)
        {
            string text = Safe(value);
            if (text == NotAvailable)
            {
                return NotAvailable;
            }

            if (text.IndexOf(',') >= 0)
            {
                string[] parts = text.Split(new char[] { ',' }, StringSplitOptions.RemoveEmptyEntries);
                List<string> items = new List<string>();
                foreach (string part in parts)
                {
                    string safe = PublicSafeIp(part.Trim());
                    if (safe != NotAvailable && !items.Contains(safe))
                    {
                        items.Add(safe);
                    }
                }
                return items.Count == 0 ? NotAvailable : string.Join(", ", items.ToArray());
            }

            string[] octets = text.Split('.');
            if (octets.Length == 4)
            {
                return octets[0] + "." + octets[1] + ".x.x";
            }

            if (text.IndexOf(':') >= 0)
            {
                return "IPv6（非表示）";
            }

            return Redacted;
        }

        private static string ReadableSize(double bytes)
        {
            if (bytes <= 0.0)
            {
                return NotAvailable;
            }

            string[] units = new string[] { "B", "KB", "MB", "GB", "TB", "PB" };
            int index = 0;
            double size = bytes;
            while (size >= 1024.0 && index < units.Length - 1)
            {
                size = size / 1024.0;
                index++;
            }

            if (index == 0)
            {
                return size.ToString("N0", CultureInfo.InvariantCulture) + " " + units[index];
            }

            return size.ToString("N1", CultureInfo.InvariantCulture) + " " + units[index];
        }

        private static int SafePercent(double used, double total)
        {
            if (total <= 0.0)
            {
                return 0;
            }

            int percent = (int)Math.Round((used / total) * 100.0, 0);
            if (percent < 0)
            {
                return 0;
            }
            if (percent > 100)
            {
                return 100;
            }
            return percent;
        }

        private static double ToDouble(object value)
        {
            if (value == null)
            {
                return 0.0;
            }

            double result;
            if (double.TryParse(Convert.ToString(value, CultureInfo.InvariantCulture), NumberStyles.Any, CultureInfo.InvariantCulture, out result))
            {
                return result;
            }

            return 0.0;
        }

        private static string[] ToStringArray(object value)
        {
            if (value == null)
            {
                return new string[0];
            }

            if (value is string[])
            {
                return (string[])value;
            }

            if (value is Array)
            {
                List<string> items = new List<string>();
                foreach (object item in (Array)value)
                {
                    items.Add(Safe(item));
                }
                return items.ToArray();
            }

            return new string[] { Safe(value) };
        }

        private static ManagementObject QueryFirst(string query)
        {
            foreach (ManagementObject item in Query(query))
            {
                return item;
            }

            return null;
        }

        private static List<ManagementObject> Query(string query)
        {
            List<ManagementObject> results = new List<ManagementObject>();
            using (ManagementObjectSearcher searcher = new ManagementObjectSearcher(query))
            {
                foreach (ManagementObject item in searcher.Get())
                {
                    results.Add(item);
                }
            }
            return results;
        }

        private static DateTime? ParseWmiDate(object value)
        {
            string text = Safe(value);
            if (text == NotAvailable)
            {
                return null;
            }

            try
            {
                return ManagementDateTimeConverter.ToDateTime(text);
            }
            catch
            {
                DateTime parsed;
                if (DateTime.TryParse(text, out parsed))
                {
                    return parsed;
                }
            }

            return null;
        }

        private static string FormatWmiDate(object value)
        {
            DateTime? date = ParseWmiDate(value);
            if (!date.HasValue)
            {
                return NotAvailable;
            }

            return date.Value.ToString("yyyy-MM-dd HH:mm:ss");
        }

        private static string FormatTimeSpan(TimeSpan span)
        {
            return ((int)span.TotalDays).ToString(CultureInfo.InvariantCulture) + "日 " +
                span.Hours.ToString(CultureInfo.InvariantCulture) + "時間 " +
                span.Minutes.ToString(CultureInfo.InvariantCulture) + "分";
        }

        private static string BatteryStatusText(object status)
        {
            int value = (int)ToDouble(status);
            switch (value)
            {
                case 1: return "放電中";
                case 2: return "AC電源に接続中";
                case 3: return "満充電";
                case 4: return "残量低下";
                case 5: return "残量わずか";
                case 6: return "充電中";
                case 7: return "充電中（高残量）";
                case 8: return "充電中（低残量）";
                case 9: return "充電中（残量わずか）";
                case 10: return "不明";
                case 11: return "一部充電済み";
                default: return NotAvailable;
            }
        }
    }

    internal sealed class Row
    {
        public string Key = "";
        public string Value = "";
    }

    internal sealed class Report
    {
        public DateTime GeneratedAt = DateTime.Now;
        public string PowerShellVersion = "N/A";
        public ComputerInfo Computer = new ComputerInfo();
        public OsInfo Os = new OsInfo();
        public CpuInfo Cpu = new CpuInfo();
        public MemoryInfo Memory = new MemoryInfo();
        public List<MemoryModuleInfo> MemoryModules = new List<MemoryModuleInfo>();
        public List<DiskInfo> Disks = new List<DiskInfo>();
        public List<PhysicalDiskInfo> PhysicalDisks = new List<PhysicalDiskInfo>();
        public List<GpuInfo> Gpus = new List<GpuInfo>();
        public List<NetworkInfo> Network = new List<NetworkInfo>();
        public BatteryInfo Battery = new BatteryInfo();
        public BiosInfo Bios = new BiosInfo();
        public DisplayInfo Display = new DisplayInfo();
        public List<string> CollectionErrors = new List<string>();
    }

    internal sealed class ComputerInfo
    {
        public string Name = "N/A";
        public string User = "N/A";
        public string Manufacturer = "N/A";
        public string Model = "N/A";
        public string SystemType = "N/A";
        public string Locale = "N/A";
    }

    internal sealed class OsInfo
    {
        public string Caption = "N/A";
        public string Version = "N/A";
        public string BuildNumber = "N/A";
        public string Architecture = "N/A";
        public string InstallDate = "N/A";
        public string LastBootUpTime = "N/A";
        public string Uptime = "N/A";
        public string SystemDrive = "N/A";
        public string Locale = "N/A";
    }

    internal sealed class CpuInfo
    {
        public string Name = "N/A";
        public string Manufacturer = "N/A";
        public string Cores = "N/A";
        public string LogicalProcessors = "N/A";
        public string MaxClockMhz = "N/A";
    }

    internal sealed class MemoryInfo
    {
        public double TotalBytes;
        public double FreeBytes;
        public double UsedBytes;
        public string Total = "N/A";
        public string Free = "N/A";
        public string Used = "N/A";
        public int UsedPercent;
        public string SlotSummary = "N/A";
    }

    internal sealed class MemoryModuleInfo
    {
        public string Bank = "N/A";
        public string Slot = "N/A";
        public string Capacity = "N/A";
        public string SpeedMhz = "N/A";
        public string Manufacturer = "N/A";
        public string PartNumber = "N/A";
    }

    internal sealed class DiskInfo
    {
        public string DriveLetter = "N/A";
        public string Label = "N/A";
        public string FileSystem = "N/A";
        public double TotalBytes;
        public double FreeBytes;
        public double UsedBytes;
        public string Total = "N/A";
        public string Free = "N/A";
        public string Used = "N/A";
        public int UsedPercent;
    }

    internal sealed class PhysicalDiskInfo
    {
        public string Model = "N/A";
        public string InterfaceType = "N/A";
        public string MediaType = "N/A";
        public string Size = "N/A";
    }

    internal sealed class GpuInfo
    {
        public string Name = "N/A";
        public string Manufacturer = "N/A";
        public string DriverVersion = "N/A";
        public string VideoMemory = "N/A";
        public string Resolution = "N/A";
    }

    internal sealed class NetworkInfo
    {
        public string Description = "N/A";
        public string IPv4 = "N/A";
        public string IPv6 = "N/A";
        public string Gateway = "N/A";
        public string Dns = "N/A";
        public string MacAddress = "N/A";
        public string DhcpEnabled = "N/A";
    }

    internal sealed class BatteryInfo
    {
        public bool Present;
        public string Summary = "検出されませんでした";
        public string ChargePercent = "N/A";
        public string Status = "N/A";
    }

    internal sealed class BiosInfo
    {
        public string Manufacturer = "N/A";
        public string Version = "N/A";
        public string ReleaseDate = "N/A";
        public string SerialNumber = "標準では非表示";
    }

    internal sealed class DisplayInfo
    {
        public string Resolution = "N/A";
    }
}
