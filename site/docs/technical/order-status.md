# Order Status

This explains what each of the order statuses in the Node GUIs mean.

## Fulfilled

The dispatch loop believes this order is filled and no further train dispatches are needed. Note that this does not necessarily mean the inventory is physically present; some inventory may be part of future incoming deliveries.

## No matching provider

There is no provider within the same topology and networks that can provide the requested cargo at the proper thresholds.

The **Unmatched** column of the manager's Inventory tab lists what these orders are missing. Cargo is left out when matching providers have enough stock to cover the deficit, even if it is still waiting for a threshold or for the rest of the order. This includes the stock of providers that can't send a train right now, for example because they reached their delivery limit or their combinator is not working. Each order is compared to the stock separately, so two orders competing for the same stock can both be left out.

Requests that don't ask for a fixed quantity of each cargo are treated differently:

- **OR** requests list every alternative that the station has less of than its signal asks for, regardless of the stock of providers.
- **ALL** item requests are not listed, as they don't name any cargo.

Orders with the **Dump** reservation type are left out of the column. To include them, disable **Hide dump requests in Unmatched** in the per-player mod settings.

## No vehicle

A provider and requester were matched, but no non-busy vehicle could be found with appropriate capacity to carry the cargo.

## Requester capacity mismatch

The capacity limits of the stations involved do not match. This usually means that all trains with sufficient capacity have been disallowed due to not being on the allow list.

## Being fulfilled

A delivery for this order has recently been routed, but the net inventory has not yet been updated.

## Provider queue full

A provider, requester, and vehicle were matched, but the provider's queue became full.

## Requester reached max deliveries

A provider, requester, and vehicle were matched, but the requester exceeded the global max delivery setting.

## Empty manifest

A vehicle was selected, but no cargo could be added to the delivery manifest.
Check the provider's locked (reserved) slots, reserved fluid capacity, and
spillover settings: they can leave no room for the matched cargo. Whole-stack rounding can also result in an empty manifest.

If reserved slots come from a circuit signal, check its value on the provider's
primary input wire. Run [the doctor](./doctor.md) to check for stale circuit
inputs or a damaged change detector.

## Late invalidation

A provider, requester, and vehicle were matched, but the delivery could not be routed. There are several possibilities:

- The vehicle became invalid. (E.g., was destroyed etc.)
- One of the two nodes became invalid (e.g., train stop destroyed, combinators destroyed...)
- The vehicle has no fuel.
