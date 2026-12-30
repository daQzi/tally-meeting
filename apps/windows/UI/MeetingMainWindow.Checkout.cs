#if TALLY_OFFICIAL
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media.Imaging;
using DingPin.Windows.Meeting.Services;
using DingPin.Windows.Services;
using QRCoder;

namespace DingPin.Windows.Meeting.UI;

public partial class MeetingMainWindow
{
    private string? _checkoutOwner;
    private CancellationTokenSource? _checkoutLifetime;
    private bool _checkoutBusy, _checkoutLoaded;
    private Guid _checkoutKey;
    private MeetingCheckout.Price? _price;
    private MeetingCheckout.Order? _order;
    private MeetingCheckout.Offer? SelectedOffer => (CheckoutOffer.SelectedItem as ComboBoxItem)?.Tag as MeetingCheckout.Offer;
    private string? SelectedMethod => (CheckoutMethod.SelectedItem as ComboBoxItem)?.Tag as string;
    private string? CheckoutOwner => _cloudAccount.IsFeatureEnabled && _cloudAccount.IsAuthenticated && !_cloudAccount.IsOfflineGrace
        && !string.IsNullOrWhiteSpace(ActiveUser) ? _cloudAccount.Config.NormalizedCloudUrl + "#" + ActiveUser : null;
    private static string CheckoutText(string key) => L10nService.Instance["checkout." + key];
    private static string Money(int amount) => $"CNY {amount / 100m:N2}";
    private MeetingCheckout CheckoutClient() => new(PinnedCaCloudTransport.Client, _cloudAccount.Config.NormalizedCloudUrl,
        _cloudAccount.CurrentAccessToken);

    private void ResetCheckout(string? owner)
    {
        _checkoutLifetime?.Cancel();
        _checkoutLifetime?.Dispose();
        _checkoutLifetime = owner == null ? null : new CancellationTokenSource();
        _checkoutOwner = owner;
        _checkoutLoaded = false;
        _checkoutBusy = false;
        _price = null;
        _order = null;
        CheckoutOffer.Items.Clear();
        CheckoutMethod.Items.Clear();
        CheckoutQr.Source = null;
        CheckoutReference.Text = CheckoutSummary.Text = CheckoutMessage.Text = CheckoutPriceHint.Text = "";
        CheckoutOptions.Visibility = CheckoutPending.Visibility = Visibility.Collapsed;
        CheckoutPanel.Visibility = owner == null ? Visibility.Collapsed : Visibility.Visible;
        CheckoutPanel.IsEnabled = true;
        CheckoutRefresh.Visibility = Visibility.Visible;
    }

    private void BindCheckout()
    {
        var owner = CheckoutOwner;
        if (owner != _checkoutOwner) ResetCheckout(owner);
        if (owner != null && !_checkoutLoaded && AccountPanel.Visibility == Visibility.Visible) _ = LoadCheckoutAsync();
        if (_price != null) UpdateCheckoutButton();
    }

    private bool IsCurrent(CancellationToken ct) => !ct.IsCancellationRequested && _checkoutOwner != null && _checkoutOwner == CheckoutOwner;

    private async Task CheckoutOperationAsync(Func<CancellationToken, Task> action)
    {
        if (_checkoutBusy || _checkoutLifetime == null || _checkoutOwner != CheckoutOwner) return;
        var ct = _checkoutLifetime.Token;
        _checkoutBusy = true;
        CheckoutPanel.IsEnabled = false;
        try { await action(ct); }
        catch (Exception ex)
        {
            if (!IsCurrent(ct)) return;
            if (_order != null) CheckoutMessage.Text = CheckoutText("manual");
            else
            {
                if (ex is MeetingCheckout.Failure) _price = null;
                CheckoutActions.Visibility = _price == null ? Visibility.Collapsed : Visibility.Visible;
                CheckoutMessage.Text = CheckoutText((ex as MeetingCheckout.Failure)?.Key ?? "failed");
            }
        }
        finally
        {
            if (IsCurrent(ct)) { _checkoutBusy = false; CheckoutPanel.IsEnabled = true; }
        }
    }

    private Task LoadCheckoutAsync(bool reload = true) => CheckoutOperationAsync(async ct =>
    {
        _price = null;
        _checkoutKey = Guid.NewGuid();
        CheckoutMessage.Text = CheckoutPriceHint.Text = "";
        CheckoutActions.Visibility = Visibility.Collapsed;
        var client = CheckoutClient();
        if (reload)
        {
            _checkoutLoaded = true;
            var previous = SelectedOffer?.OfferId;
            CheckoutOptions.Visibility = Visibility.Collapsed;
            CheckoutOffer.Items.Clear();
            var rows = await client.OffersAsync(ct);
            if (!IsCurrent(ct)) return;
            if (rows.Length == 0) { CheckoutMessage.Text = CheckoutText("unavailable"); return; }
            foreach (var row in rows)
            {
                var name = row.Bundle ? "Tally Pro (Remote + Meeting)" : "Meeting Pro";
                var title = $"{name} · {row.DurationDays} {CheckoutText("days")} · {Money(row.AmountMinor)}";
                CheckoutOffer.Items.Add(new ComboBoxItem { Content = title, Tag = row });
            }
            CheckoutOffer.SelectedIndex = Math.Max(0, Array.FindIndex(rows, o => o.OfferId == previous));
            CheckoutOptions.Visibility = Visibility.Visible;
        }
        if (SelectedOffer is not { } offer) return;
        var method = SelectedMethod;
        CheckoutMethod.Items.Clear();
        foreach (var id in offer.Methods) CheckoutMethod.Items.Add(new ComboBoxItem { Content = CheckoutText(id), Tag = id });
        CheckoutMethod.SelectedIndex = Math.Max(0, Array.IndexOf(offer.Methods, method));
        var price = await client.PriceAsync(offer, ct);
        if (!IsCurrent(ct)) return;
        _price = price;
        if (price.Upgrade is { } quote)
        {
            var target = quote.UpgradeTargetPlan == "meeting_pro" ? "Meeting Pro" : "Remote Pro";
            CheckoutPriceHint.Text = $"{CheckoutText("upgrade")} · {target} · {CheckoutText("until")} {quote.EndsAt.LocalDateTime:g}";
        }
        else if (price.Ineligible) CheckoutPriceHint.Text = CheckoutText("ineligible");
        UpdateCheckoutButton();
        CheckoutActions.Visibility = Visibility.Visible;
    });

    private void UpdateCheckoutButton()
    {
        if (_price == null || SelectedOffer is not { } offer) return;
        var action = _price.Upgrade != null ? "upgrade" : _listenEngine.Membership?.Active == true ? "renew" : "buy";
        CheckoutSubmit.Content = $"{CheckoutText(action)} · {Money(_price.Upgrade?.AmountMinor ?? offer.AmountMinor)}";
    }

    private async void OnCheckoutRefresh(object sender, RoutedEventArgs e)
    {
        await LoadCheckoutAsync();
        await RefreshMembershipAsync();
    }

    private async void OnCheckoutOfferChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_checkoutBusy && SelectedOffer != null) await LoadCheckoutAsync(false);
    }

    private void OnCheckoutMethodChanged(object sender, SelectionChangedEventArgs e) => _checkoutKey = Guid.NewGuid();

    private async void OnCheckoutBack(object sender, RoutedEventArgs e)
    {
        ResetCheckout(CheckoutOwner);
        await LoadCheckoutAsync();
    }

    private async void OnCheckoutSubmit(object sender, RoutedEventArgs e) => await CheckoutOperationAsync(async ct =>
    {
        if (_order != null || SelectedOffer is not { } offer || _price == null || SelectedMethod is not { } method) return;
        var order = await CheckoutClient().SubmitAsync(offer, method, _price, _checkoutKey, ct);
        if (!IsCurrent(ct)) return;
        _order = order;
        CheckoutOptions.Visibility = CheckoutRefresh.Visibility = Visibility.Collapsed;
        if (order.Status != "pending_payment") { await FinishCheckoutAsync(order.Status); return; }
        CheckoutPending.Visibility = Visibility.Visible;
        var name = offer.Bundle ? "Tally Pro" : "Meeting Pro";
        CheckoutSummary.Text = $"{name} · {CheckoutText(order.PaymentMethod!)} · {Money(order.AmountMinor)}";
        CheckoutReference.Text = order.OrderId;
        CheckoutOpen.Visibility = order.Checkout == null ? Visibility.Collapsed : Visibility.Visible;
        _ = PollCheckoutAsync(order.OrderId, ct);
        CheckoutQr.Source = PaymentQr(order.QrPayload);
        CheckoutQr.Visibility = CheckoutQr.Source == null ? Visibility.Collapsed : Visibility.Visible;
        CheckoutMessage.Text = CheckoutText(CheckoutQr.Source == null && order.Checkout == null ? "invalid" : "pending");
    });

    private static BitmapImage? PaymentQr(string? payload)
    {
        if (string.IsNullOrWhiteSpace(payload)) return null;
        using var generator = new QRCodeGenerator();
        using var data = generator.CreateQrCode(payload, QRCodeGenerator.ECCLevel.M);
        using var code = new PngByteQRCode(data);
        using var stream = new MemoryStream(code.GetGraphic(6));
        var image = new BitmapImage();
        image.BeginInit();
        image.CacheOption = BitmapCacheOption.OnLoad;
        image.StreamSource = stream;
        image.EndInit();
        image.Freeze();
        return image;
    }

    private void OnCheckoutOpen(object sender, RoutedEventArgs e)
    {
        if (_checkoutOwner != CheckoutOwner || _order?.Checkout is not { } url) return;
        try { Process.Start(new ProcessStartInfo(url.AbsoluteUri) { UseShellExecute = true }); }
        catch (Exception ex) when (ex is Win32Exception or InvalidOperationException) { CheckoutMessage.Text = CheckoutText("failed"); }
    }

    private async Task PollCheckoutAsync(string orderId, CancellationToken ct)
    {
        for (var i = 1; i <= 60; i++)
        {
            try { await Task.Delay(TimeSpan.FromSeconds(5), ct); }
            catch (OperationCanceledException) { return; }
            if (!IsCurrent(ct) || _order?.OrderId != orderId) return;
            await CheckOrderAsync(i % 4 == 0);
        }
        if (IsCurrent(ct) && _order?.OrderId == orderId) CheckoutMessage.Text = CheckoutText("manual");
    }

    private async void OnCheckoutVerify(object sender, RoutedEventArgs e) => await CheckOrderAsync(true);

    private Task CheckOrderAsync(bool verify) => CheckoutOperationAsync(async ct =>
    {
        if (_order == null) return;
        var status = await CheckoutClient().CheckAsync(_order, verify, ct);
        if (!IsCurrent(ct)) return;
        if (status == "pending_payment") CheckoutMessage.Text = CheckoutText("pending");
        else await FinishCheckoutAsync(status);
    });

    private async Task FinishCheckoutAsync(string status)
    {
        _order = null;
        _price = null;
        CheckoutPending.Visibility = Visibility.Collapsed;
        CheckoutRefresh.Visibility = Visibility.Visible;
        CheckoutQr.Source = null;
        CheckoutMessage.Text = CheckoutText(status == "paid" ? "paid" : "closed");
        await RefreshMembershipAsync();
    }
}
#endif
