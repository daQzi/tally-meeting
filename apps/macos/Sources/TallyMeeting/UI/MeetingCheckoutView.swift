#if TALLY_OFFICIAL
import AppKit
import CoreImage
import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI

@Observable @MainActor
final class MeetingStore {
    private(set) var offers: [MeetingCheckout.Offer] = []
    private(set) var selected: MeetingCheckout.Offer?
    private(set) var method = ""
    private(set) var price: MeetingCheckout.Price?
    private(set) var order: MeetingCheckout.Order?
    private(set) var message = ""
    private(set) var busy = false
    private var owner: String?
    private var idempotencyKey = UUID()
    private var polling: Task<Void, Never>?
    private var generation = 0

    func bind(_ id: String?) {
        guard owner != id else { return }
        owner = id
        reset()
    }

    func reset() {
        polling?.cancel()
        polling = nil
        generation &+= 1
        message = ""
        offers = []
        selected = nil
        price = nil
        order = nil
        busy = false
        idempotencyKey = UUID()
    }

    func changeMethod(_ value: String) {
        guard !busy, selected?.methods.contains(value) == true, method != value else { return }
        method = value
        idempotencyKey = UUID()
    }

    private func api(_ app: MeetingAppState) throws -> MeetingCheckout {
        guard let owner, app.managedAccountID == owner else { throw MeetingCheckout.Failure.session }
        return MeetingCheckout(cloud: MeetingCloudTransport.cloud, token: app.cloudAccount.currentAccessTokenSnapshot()) {
            try await MeetingCloudTransport.session.data(for: $0)
        }
    }

    func load(_ app: MeetingAppState, selection: MeetingCheckout.Offer? = nil) async {
        bind(app.managedAccountID)
        guard !busy, order == nil else { return }
        busy = true
        let revision = generation
        defer { if revision == generation { busy = false } }
        message = ""
        price = nil
        idempotencyKey = UUID()
        do {
            let client = try api(app)
            if selection == nil {
                offers = []
                let rows = try await client.offers()
                guard revision == generation, owner == app.managedAccountID else { return }
                offers = rows
            }
            selected = selection ?? offers.first(where: { $0.id == selected?.id }) ?? offers.first
            guard let selected else { message = "unavailable"; return }
            if !selected.methods.contains(method) { method = selected.methods[0] }
            let value = try await client.price(selected)
            guard revision == generation, owner == app.managedAccountID else { return }
            price = value
        } catch {
            guard revision == generation, owner == app.managedAccountID else { return }
            message = (error as? MeetingCheckout.Failure)?.rawValue ?? "failed"
        }
    }

    func submit(_ app: MeetingAppState) async {
        guard !busy, order == nil, let selected, let price else { return }
        busy = true
        let revision = generation
        defer { if revision == generation { busy = false } }
        do {
            let result = try await api(app).submit(selected, method: method, price: price, key: idempotencyKey)
            guard revision == generation, owner == app.managedAccountID else { return }
            order = result
            if result.status != "pending_payment" { await finish(result.status, app: app); return }
            message = "pending"
            polling = Task { [weak self, weak app] in
                for tick in 1...60 {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    guard let self, let app, !Task.isCancelled, self.generation == revision, self.order?.id == result.id else { return }
                    await self.check(app, verify: tick.isMultiple(of: 4))
                }
                if self?.generation == revision { self?.message = "manual" }
            }
        } catch {
            guard revision == generation, owner == app.managedAccountID else { return }
            let failure = error as? MeetingCheckout.Failure
            if failure != nil { self.price = nil }
            message = failure?.rawValue ?? "failed"
        }
    }

    func check(_ app: MeetingAppState, verify: Bool = true) async {
        guard let order, !busy else { return }
        busy = true
        let revision = generation
        defer { if revision == generation { busy = false } }
        do {
            let status = try await api(app).check(order, verify: verify)
            guard revision == generation, owner == app.managedAccountID else { return }
            if status == "pending_payment" { message = "pending" }
            else { await finish(status, app: app) }
        } catch {
            guard revision == generation, owner == app.managedAccountID else { return }
            message = "manual"
        }
    }

    private func finish(_ status: String, app: MeetingAppState) async {
        // This may be called by the poller itself. Retire it without cancelling the refresh below.
        polling = nil
        order = nil
        price = nil
        offers = []
        selected = nil
        message = status == "paid" ? "paid" : "closed"
        await app.refreshManagedCatalog()
    }
}

struct MeetingCheckoutView: View {
    let app: MeetingAppState
    let palette: PrismPalette
    private var store: MeetingStore { app.store }
    private func text(_ key: String) -> String { L10n.tr("checkout." + key, default: key) }
    private func money(_ amount: Int) -> String { (Decimal(amount) / 100).formatted(.currency(code: "CNY")) }
    private func plan(_ offer: MeetingCheckout.Offer) -> String {
        let name = offer.bundle ? "Tally Pro (Remote + Meeting)" : "Meeting Pro"
        return "\(name) · \(offer.duration_days) \(text("days")) · \(money(offer.amount_minor))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(text("title")).font(.system(size: 13, weight: .semibold))
                if store.busy { ProgressView().controlSize(.small) }
                Spacer()
                if store.order == nil {
                    Button {
                        Task { await store.load(app); await app.refreshManagedCatalog() }
                    } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain).help(L10n.tr("managed.refresh", default: "Refresh"))
                }
            }
            if let order = store.order {
                pending(order)
            } else if let offer = store.selected, !store.offers.isEmpty {
                options(offer)
            }
            if !store.message.isEmpty {
                Text(text(store.message)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .monospacedDigit().padding(14).disabled(store.busy)
        .task(id: app.managedAccountID) {
            store.bind(app.managedAccountID)
            if store.order == nil && (store.message.isEmpty || store.message == "failed") { await store.load(app) }
        }
    }

    private func options(_ offer: MeetingCheckout.Offer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(text("title"), selection: Binding(get: { offer.id }, set: { id in
                if let next = store.offers.first(where: { $0.id == id }) { Task { await store.load(app, selection: next) } }
            })) {
                ForEach(store.offers) { Text(plan($0)).tag($0.id) }
            }.labelsHidden().frame(maxWidth: .infinity)
            if let price = store.price {
                if let quote = price.quote {
                    let target = quote.upgrade_target_plan == "meeting_pro" ? "Meeting Pro" : "Remote Pro"
                    Text("\(text("upgrade")) · \(target) · \(text("until")) \(quote.ends_at.formatted(date: .abbreviated, time: .shortened))")
                        .font(.callout)
                } else if price == .ineligible {
                    Text(text("ineligible")).font(.callout).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Picker(text("method"), selection: Binding(get: { store.method }, set: { store.changeMethod($0) })) {
                        ForEach(offer.methods, id: \.self) { Text(text($0)).tag($0) }
                    }.frame(maxWidth: .infinity)
                    let action = price.quote != nil ? "upgrade" : (app.hasMeetingCloudProAccess ? "renew" : "buy")
                    Button("\(text(action)) · \(money(price.quote?.amount_minor ?? offer.amount_minor))") {
                        Task { await store.submit(app) }
                    }.buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                }
            }
        }
    }

    private func pending(_ order: MeetingCheckout.Order) -> some View {
        VStack(spacing: 12) {
            let qr = order.qrPayload.flatMap(qrImage)
            if let qr {
                Image(nsImage: qr).interpolation(.none).resizable().frame(width: 150, height: 150)
                    .padding(10).background(Color.white).frame(maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("\(order.plan_id == "meeting_pro" ? "Meeting Pro" : "Tally Pro") · \(text(order.payment_method ?? "method")) · \(money(order.amount_minor))")
                    .font(.headline)
                Text(order.id).font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)
                if let url = order.checkoutURL {
                    Link(text("open"), destination: url)
                } else if qr == nil { Text(text("invalid")) }
                ViewThatFits(in: .horizontal) {
                    HStack { paymentActions }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading) { paymentActions }
                }
            }
        }
    }

    @ViewBuilder
    private var paymentActions: some View {
        Button(text("verify")) { Task { await store.check(app) } }
            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
        Button(text("back")) { store.reset(); Task { await store.load(app) } }
            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
    }

    private func qrImage(_ payload: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        guard let image = filter.outputImage,
              let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }
}
#endif
