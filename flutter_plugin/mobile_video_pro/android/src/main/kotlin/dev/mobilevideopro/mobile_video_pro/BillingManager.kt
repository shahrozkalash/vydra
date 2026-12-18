package dev.mobilevideopro.mobile_video_pro

import android.app.Activity
import android.content.Context
import android.os.Handler
import android.os.Looper
import com.android.billingclient.api.AcknowledgePurchaseParams
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.PurchasesUpdatedListener
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import io.flutter.plugin.common.MethodChannel

// ------------------------------------------------------------------
// Vydra Pass store billing (M5, P4): Google Play Billing Library
// 7.1.1, code-complete and honestly inert until the app is
// installed from the Play Store (M6 — there is no Play listing
// yet, so on a sideloaded build the connection simply reports
// unavailable and the Dart side says so in plain words).
//
// Entitlement discipline: this layer only ever REPORTS the
// store-signed purchase data Play returns (product id, order
// id, purchase token, purchase time). The Dart PremiumController
// turns that data into entitlement — nothing here, and no user
// input anywhere, can mint a Pass.
// ------------------------------------------------------------------

class BillingManager(
    private val context: Context,
    private val activityProvider: () -> Activity?,
    private val onPurchase: (Map<String, Any?>) -> Unit,
) {
    /** A MethodChannel.Result that completes at most once, so a
     *  late billing callback after a timeout cannot crash the
     *  channel by answering twice. */
    private class OnceResult(private val result: MethodChannel.Result) {
        private var done = false

        @Synchronized
        fun success(value: Any?) {
            if (!done) {
                done = true
                result.success(value)
            }
        }

        @Synchronized
        fun error(code: String, message: String?) {
            if (!done) {
                done = true
                result.error(code, message, null)
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var client: BillingClient? = null
    private var connecting = false
    private val connectWaiters = mutableListOf<(Boolean, Int) -> Unit>()
    private val detailsCache = mutableMapOf<String, ProductDetails>()

    private val purchasesListener = PurchasesUpdatedListener { billingResult, purchases ->
        when (billingResult.responseCode) {
            BillingClient.BillingResponseCode.OK -> {
                purchases?.forEach { handlePurchase(it) }
            }
            BillingClient.BillingResponseCode.USER_CANCELED -> {
                onPurchase(mapOf("state" to "cancelled"))
            }
            else -> {
                onPurchase(
                    mapOf(
                        "state" to "error",
                        "code" to billingResult.responseCode,
                    )
                )
            }
        }
    }

    private fun billingClient(): BillingClient {
        var c = client
        if (c == null) {
            c = BillingClient.newBuilder(context)
                .setListener(purchasesListener)
                .enablePendingPurchases(
                    PendingPurchasesParams.newBuilder()
                        .enableOneTimeProducts()
                        .build()
                )
                .build()
            client = c
        }
        return c
    }

    /** Runs [cb] once the billing service is connected (or has
     *  definitively failed to connect, e.g. the app was not
     *  installed from the Play Store). A 10-second timeout
     *  guarantees the callback fires. */
    private fun ensureConnected(cb: (Boolean, Int) -> Unit) {
        val c = billingClient()
        if (c.isReady) {
            cb(true, BillingClient.BillingResponseCode.OK)
            return
        }
        connectWaiters.add(cb)
        mainHandler.postDelayed({
            if (connectWaiters.remove(cb)) {
                cb(false, BillingClient.BillingResponseCode.SERVICE_UNAVAILABLE)
            }
        }, 10_000)
        if (connecting) return
        connecting = true
        c.startConnection(object : BillingClientStateListener {
            override fun onBillingSetupFinished(billingResult: BillingResult) {
                connecting = false
                val ok =
                    billingResult.responseCode == BillingClient.BillingResponseCode.OK
                flushWaiters(ok, billingResult.responseCode)
            }

            override fun onBillingServiceDisconnected() {
                connecting = false
                flushWaiters(false, BillingClient.BillingResponseCode.SERVICE_DISCONNECTED)
            }
        })
    }

    private fun flushWaiters(ok: Boolean, code: Int) {
        val waiters = connectWaiters.toList()
        connectWaiters.clear()
        waiters.forEach { it(ok, code) }
    }

    private fun purchaseMap(p: Purchase): Map<String, Any?> = mapOf(
        "productId" to p.products.firstOrNull(),
        "orderId" to p.orderId,
        "purchaseToken" to p.purchaseToken,
        "purchaseTimeMs" to p.purchaseTime,
        "state" to "purchased",
    )

    private fun handlePurchase(p: Purchase) {
        if (p.purchaseState != Purchase.PurchaseState.PURCHASED) return
        if (!p.isAcknowledged) {
            // Unacknowledged purchases are refunded by Play after
            // three days — acknowledge both subscriptions and
            // the (non-consumable) lifetime purchase.
            val params = AcknowledgePurchaseParams.newBuilder()
                .setPurchaseToken(p.purchaseToken)
                .build()
            billingClient().acknowledgePurchase(params) { /* best effort */ }
        }
        onPurchase(purchaseMap(p))
    }

    /** Channel op: is billing usable on this install at all? */
    fun status(result: MethodChannel.Result) {
        val once = OnceResult(result)
        ensureConnected { ok, code ->
            once.success(
                mapOf(
                    "available" to ok,
                    "code" to code,
                )
            )
        }
    }

    /** Channel op: the store's own titles/prices for the Pass
     *  products (empty list when billing is unavailable or the
     *  products do not exist yet — no Play listing until M6). */
    fun products(subIds: List<String>, lifetimeId: String?, result: MethodChannel.Result) {
        val once = OnceResult(result)
        ensureConnected { ok, _ ->
            if (!ok) {
                once.success(emptyList<Any>())
                return@ensureConnected
            }
            val c = billingClient()
            val wanted = mutableListOf<QueryProductDetailsParams.Product>()
            for (id in subIds) {
                wanted.add(
                    QueryProductDetailsParams.Product.newBuilder()
                        .setProductId(id)
                        .setProductType(BillingClient.ProductType.SUBS)
                        .build()
                )
            }
            if (!lifetimeId.isNullOrEmpty()) {
                wanted.add(
                    QueryProductDetailsParams.Product.newBuilder()
                        .setProductId(lifetimeId)
                        .setProductType(BillingClient.ProductType.INAPP)
                        .build()
                )
            }
            if (wanted.isEmpty()) {
                once.success(emptyList<Any>())
                return@ensureConnected
            }
            val params = QueryProductDetailsParams.newBuilder()
                .setProductList(wanted)
                .build()
            c.queryProductDetailsAsync(params) { billingResult, detailsList ->
                if (billingResult.responseCode != BillingClient.BillingResponseCode.OK) {
                    once.success(emptyList<Any>())
                    return@queryProductDetailsAsync
                }
                val out = mutableListOf<Map<String, Any?>>()
                for (d in detailsList) {
                    detailsCache[d.productId] = d
                    val isSub = d.productType == BillingClient.ProductType.SUBS
                    val price = if (isSub) {
                        d.subscriptionOfferDetails
                            ?.firstOrNull()
                            ?.pricingPhases
                            ?.pricingPhaseList
                            ?.firstOrNull()
                            ?.formattedPrice
                    } else {
                        d.oneTimePurchaseOfferDetails?.formattedPrice
                    }
                    out.add(
                        mapOf(
                            "productId" to d.productId,
                            "title" to d.title,
                            "priceLabel" to price,
                            "isSub" to isSub,
                        )
                    )
                }
                once.success(out)
            }
        }
    }

    /** Channel op: open the Play purchase sheet for one Pass
     *  product. The result only reports whether the sheet
     *  opened — the entitlement arrives separately, from the
     *  store-signed purchase data, via [onPurchase]. */
    fun buy(productId: String?, isSub: Boolean, result: MethodChannel.Result) {
        val once = OnceResult(result)
        val activity = activityProvider()
        if (productId.isNullOrEmpty() || activity == null) {
            once.error("billing_unavailable", "The Play Store is not available here.")
            return
        }
        ensureConnected { ok, _ ->
            if (!ok) {
                once.error(
                    "billing_unavailable",
                    "The Play Store is not available here."
                )
                return@ensureConnected
            }
            val cached = detailsCache[productId]
            if (cached != null) {
                launch(activity, cached, isSub, once)
            } else {
                val params = QueryProductDetailsParams.newBuilder()
                    .setProductList(
                        listOf(
                            QueryProductDetailsParams.Product.newBuilder()
                                .setProductId(productId)
                                .setProductType(
                                    if (isSub) {
                                        BillingClient.ProductType.SUBS
                                    } else {
                                        BillingClient.ProductType.INAPP
                                    }
                                )
                                .build()
                        )
                    )
                    .build()
                billingClient().queryProductDetailsAsync(params) { billingResult, detailsList ->
                    val details = detailsList.firstOrNull()
                    if (billingResult.responseCode != BillingClient.BillingResponseCode.OK ||
                        details == null
                    ) {
                        once.error(
                            "billing_unavailable",
                            "That Pass option is not available yet."
                        )
                    } else {
                        detailsCache[details.productId] = details
                        launch(activity, details, isSub, once)
                    }
                }
            }
        }
    }

    private fun launch(
        activity: Activity,
        details: ProductDetails,
        isSub: Boolean,
        once: OnceResult,
    ) {
        val paramsBuilder = BillingFlowParams.ProductDetailsParams.newBuilder()
            .setProductDetails(details)
        if (isSub) {
            val offerToken = details.subscriptionOfferDetails
                ?.firstOrNull()
                ?.offerToken
            if (offerToken == null) {
                once.error(
                    "billing_unavailable",
                    "That Pass option is not available yet."
                )
                return
            }
            paramsBuilder.setOfferToken(offerToken)
        }
        val flowParams = BillingFlowParams.newBuilder()
            .setProductDetailsParamsList(listOf(paramsBuilder.build()))
            .build()
        val billingResult = billingClient().launchBillingFlow(activity, flowParams)
        if (billingResult.responseCode == BillingClient.BillingResponseCode.OK) {
            once.success(null)
        } else {
            once.error(
                "billing_unavailable",
                "The Play Store could not open the purchase sheet."
            )
        }
    }

    /** Channel op: the purchases this Play account currently
     *  owns (subscriptions + the lifetime product) — the
     *  restore path. Null when billing is unavailable. */
    fun restore(result: MethodChannel.Result) {
        val once = OnceResult(result)
        ensureConnected { ok, _ ->
            if (!ok) {
                once.success(null)
                return@ensureConnected
            }
            val c = billingClient()
            val collected = mutableListOf<Map<String, Any?>>()
            var pending = 2
            var anyQueryFailed = false
            fun done() {
                pending -= 1
                if (pending == 0) {
                    // A failed query means "unknown", never "owns
                    // nothing": returning an empty list here would
                    // wipe a paying user's stored entitlement on a
                    // transient Play error (fixed 2026-12-18).
                    // Null tells the Dart side to change nothing.
                    if (anyQueryFailed) {
                        once.success(null)
                    } else {
                        once.success(collected.toList())
                    }
                }
            }
            for (type in listOf(
                BillingClient.ProductType.SUBS,
                BillingClient.ProductType.INAPP,
            )) {
                val params = QueryPurchasesParams.newBuilder()
                    .setProductType(type)
                    .build()
                c.queryPurchasesAsync(params) { billingResult, purchases ->
                    if (billingResult.responseCode ==
                        BillingClient.BillingResponseCode.OK
                    ) {
                        for (p in purchases) {
                            if (p.purchaseState ==
                                Purchase.PurchaseState.PURCHASED
                            ) {
                                handlePurchaseSilent(p)
                                collected.add(purchaseMap(p))
                            }
                        }
                    } else {
                        anyQueryFailed = true
                    }
                    done()
                }
            }
        }
    }

    /** Acknowledge a restored purchase if needed, WITHOUT
     *  emitting it as a fresh purchase event (the restore
     *  result itself carries the data). */
    private fun handlePurchaseSilent(p: Purchase) {
        if (!p.isAcknowledged) {
            val params = AcknowledgePurchaseParams.newBuilder()
                .setPurchaseToken(p.purchaseToken)
                .build()
            billingClient().acknowledgePurchase(params) { /* best effort */ }
        }
    }
}
