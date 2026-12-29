using System;
using System.Diagnostics;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using DingPin.Windows.Services;

namespace DingPin.Windows.UI.Controls;

public partial class CloudLoginPanel : UserControl
{
    private CloudAccountService? _account;
    private Action? _signedIn;
    private CloudAccountService.SignInMethods? _methods;
    private CancellationTokenSource? _operation;
    private readonly DispatcherTimer _resend = new() { Interval = TimeSpan.FromSeconds(1) };
    private long _nextCodeAt;
    private bool _useCode;

    public CloudLoginPanel()
    {
        InitializeComponent();
        _resend.Tick += (_, _) => UpdateResend();
        IsVisibleChanged += (_, _) =>
        {
            if (IsVisible) _ = LoadAsync();
            else Reset();
        };
        Unloaded += (_, _) => Reset();
    }

    public void Attach(CloudAccountService account, Action signedIn)
    {
        _account = account;
        _signedIn = signedIn;
        if (IsVisible) _ = LoadAsync();
    }

    public void Reset()
    {
        CancelOperation();
        _resend.Stop();
        _methods = null;
        Identifier.Clear();
        ClearSecrets();
        Form.Visibility = Retry.Visibility = Visibility.Collapsed;
    }

    private void ClearSecrets()
    {
        Password.Clear();
        Confirm.Clear();
        Code.Clear();
        Status.Text = string.Empty;
    }

    private static string Text(string key, string? fallback = null) => L10nService.Instance.Get("cloud.login." + key, fallback);

    private void SetStatus(string text, bool error = false)
    {
        Status.SetResourceReference(TextBlock.ForegroundProperty, error ? "DpAlertBrush" : "DpMutedBrush");
        Status.Text = text;
    }

    private void UpdateResend()
    {
        var remaining = (int)Math.Ceiling((_nextCodeAt - Environment.TickCount64) / 1000.0);
        SendCode.IsEnabled = remaining <= 0;
        SendCode.Content = remaining > 0 ? $"{remaining}s" : Text("send_code");
        if (remaining <= 0) _resend.Stop();
        else _resend.Start();
    }

    private async Task LoadAsync()
    {
        if (_account?.RequiresLoginGate != true) return;
        Retry.Content = Text("retry", "重试");
        Retry.Visibility = Visibility.Collapsed;
        await RunAsync(async ct =>
        {
            var methods = await _account.GetSignInMethodsAsync(ct);
            ct.ThrowIfCancellationRequested();
            _methods = methods;
            _useCode = !methods.Password && methods.EmailCode;
            SignIn.IsChecked = true;
            foreach (var button in Providers.Children.OfType<Button>())
                button.Visibility = methods.Providers.Contains((string)button.Tag) ? Visibility.Visible : Visibility.Collapsed;
            Providers.Visibility = methods.Providers.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            Credentials.Visibility = methods.Password || methods.EmailCode ? Visibility.Visible : Visibility.Collapsed;
            OtherLabel.Visibility = methods.Providers.Length > 0 && (methods.Password || methods.EmailCode) ? Visibility.Visible : Visibility.Collapsed;
            UpdateMode();
            Form.Visibility = Visibility.Visible;
        });
        if (_methods == null && IsVisible && _operation == null) Retry.Visibility = Visibility.Visible;
    }

    private void UpdateMode()
    {
        if (_methods == null) return;
        ClearSecrets();
        var register = !_useCode && Register.IsChecked == true;
        var l10n = L10nService.Instance;
        SignIn.Content = Text("continue");
        Register.Content = Text("register", "注册账号");
        PasswordLabel.Text = Text("password", l10n.Get("account.login.password", "密码"));
        ConfirmLabel.Text = Text("confirm_password", l10n.Get("account.login.confirm_password", "确认密码"));
        IdentifierLabel.Text = _useCode || (register && _methods.EmailPassword) ? Text("email") :
            _methods.EmailPassword ? Text("identifier") : l10n.Get("account.login.identifier", "用户名");
        ModeSwitch.Visibility = Passwords.Visibility = _useCode ? Visibility.Collapsed : Visibility.Visible;
        Verification.Visibility = _useCode ? Visibility.Visible : Visibility.Collapsed;
        ConfirmRow.Visibility = register ? Visibility.Visible : Visibility.Collapsed;
        Submit.Content = register ? Register.Content : Text("continue");
        ToggleEmail.Visibility = _methods.EmailCode && _methods.Password ? Visibility.Visible : Visibility.Collapsed;
        ToggleEmail.Content = Text(_useCode ? "use_password" : "use_email");
        UpdateResend();
    }

    private void ModeChanged(object sender, RoutedEventArgs e) => UpdateMode();
    private void ToggleEmailClicked(object sender, RoutedEventArgs e)
    {
        _useCode = !_useCode;
        SignIn.IsChecked = true;
        UpdateMode();
    }

    private void CancelOperation()
    {
        var operation = _operation;
        _operation = null;
        operation?.Cancel();
        Form.IsEnabled = true;
        Cancel.Visibility = Visibility.Collapsed;
        Status.Text = string.Empty;
    }

    private async Task RunAsync(Func<CancellationToken, Task> action, bool browser = false)
    {
        if (_operation != null || !IsVisible || _account?.RequiresLoginGate != true) return;
        using var operation = new CancellationTokenSource();
        _operation = operation;
        Form.IsEnabled = false;
        Cancel.Visibility = browser ? Visibility.Visible : Visibility.Collapsed;
        SetStatus(browser ? Text("waiting") : "…");
        try
        {
            await action(operation.Token);
            if (_account.IsAuthenticated) _signedIn?.Invoke();
        }
        catch (OperationCanceledException) when (operation.IsCancellationRequested) { }
        catch (Exception ex)
        {
            if (_operation == operation) SetStatus(ex is InvalidOperationException ? ex.Message : Text("failed"), error: true);
        }
        finally
        {
            if (_operation == operation)
            {
                _operation = null;
                Form.IsEnabled = true;
                Cancel.Visibility = Visibility.Collapsed;
            }
        }
    }

    private async void SendCodeClicked(object sender, RoutedEventArgs e) => await RunAsync(async ct =>
    {
        var seconds = await _account!.RequestEmailCodeAsync(Identifier.Text, ct);
        ct.ThrowIfCancellationRequested();
        _nextCodeAt = Environment.TickCount64 + seconds * 1000L;
        Code.Clear();
        UpdateResend();
        SetStatus(Text("code_sent"));
    });

    private async void SubmitClicked(object sender, RoutedEventArgs e)
    {
        if (_methods == null || !Submit.IsEnabled) return;
        if (Register.IsChecked == true && !_useCode)
        {
            if (_methods.EmailPassword && !Identifier.Text.Contains('@'))
            {
                SetStatus(Text("invalid_email"), error: true);
                return;
            }
            if (Confirm.Password != Password.Password)
            {
                SetStatus(Text("mismatch", "两次输入的密码不一致。"), error: true);
                return;
            }
        }
        await RunAsync(ct => _useCode ? _account!.LoginWithEmailCodeAsync(Identifier.Text, Code.Text.Trim(), ct) :
            Register.IsChecked == true ? _account!.RegisterWithPasswordAsync(Identifier.Text, Password.Password, ct) :
            _account!.LoginWithPasswordAsync(Identifier.Text, Password.Password, ct));
    }

    private async void ProviderClicked(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: string provider } || _methods?.Providers.Contains(provider) != true) return;
        ClearSecrets();
        await RunAsync(ct => _account!.LoginWithBrowserAsync(provider, uri =>
        {
            using var process = Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true });
        }, ct), browser: true);
    }

    private void CancelClicked(object sender, RoutedEventArgs e) => CancelOperation();
    private async void RetryClicked(object sender, RoutedEventArgs e) => await LoadAsync();
}
