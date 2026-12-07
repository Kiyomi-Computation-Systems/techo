# Brief: circuit lists a router's routes as data

Date: 2026-12-06
For: circuit (`../circuit`), read at `08ce31b`
Filed as: https://github.com/Kiyomi-Computation-Systems/circuit/issues/60
Taken up: 2026-12-06, circuit `45697ce` (#61), `routes-table`. Techo pins it and uses it
(slice 13); the section "What Techo does until then" is history.
This is the snapshot handed over. Once circuit takes it up, circuit's own
`.plans/` is the truth. The application the issue speaks of is Techo
([slice 13's plan](../2026-12-06-slice-13-openapi.md)).

## Summary

A router knows every route it serves, but nothing can ask it. This asks for one pure procedure that answers a route list as plain data: each joined template, its name, and its methods.

## Why

An application wants to check its own route table against something else:

- **an API description** (Techo is writing an OpenAPI file, and wants a test that every route served is described and every route described is served);
- a "no route without a test" check;
- a route listing for an operator.

Today none of these can be written against the router:

- `route`, `group` and `mount` answer records that are sealed and opaque, with no exported accessor;
- `make-router` answers a handler, and the table inside it is private;
- `req-route` gives the joined template, but only for a request that matched, one at a time.

So the only way to list an application's routes is to scan its source.

It is also a first step toward reverse routing, which the design already plans ("a route keeps an optional name now"): both need the table readable from outside.

## What is asked

One exported procedure, pure, in `(circuit router)`. A sketch, the name and shape are circuit's to choose:

```scheme
;; routes-table : (Listof Route) -> (Listof RouteInfo)
;; RouteInfo = (List String (U Symbol #f) (Listof Symbol))
;;   the joined template, the name or #f, the methods
(routes-table
 (list (route "/health" (GET health))
       (group "/v1" '()
              (route "/nodes/:id" 'node (GET get-node) (PUT put-node)))))
;; => (("/health" #f (GET)) ("/v1/nodes/:id" node (GET PUT)))
```

- **It takes what `make-router` takes:** a list of routes, groups and mounts.
- **Groups are flattened:** each template is the joined one, written as `req-route` writes it, so the two can be compared.
- **Methods are the symbols a request names them by,** in the order given; `ANY` for an `ANY` entry.
- **No handler and no middleware is in the answer.** It is data that can be printed and compared with `equal?`.
- **A mount is listed and told apart from a route** (how is circuit's choice: a marker in the methods' place, say). What a mount serves inside is its handler's business and is not listed.
- **The order is the order given.**

`make-router` already builds this list for itself (`flatten`, then its checks), so the work is mostly choosing what to show.

## Questions for circuit

1. Does it check what `make-router` checks (a bad joined template, two templates of one shape, two routes of one name), or list whatever it is given?
2. Is the answer a list of lists, or records with accessors? A list is simpler to compare in a test; records leave room to add fields.
3. Should it live on the routes (as above), or on the built router? The routes are simpler: a router is a plain handler today.

## Not asked

- Reverse routing (a path from a name and params).
- Anything about a mount's inner routes.
- Any change to how a request is routed.

## Who needs it and when

Techo, for its OpenAPI description. It is not blocked: it can keep its own list beside its routes until this exists, and would switch to this.

## What Techo does until then

- Its three route libraries (`key-routes`, `login-routes`, `node-routes`)
  each answer a list of circuit's routes. Those are opaque too, so Techo
  cannot read a template or a method out of them.
- So slice 13 keeps its own list of routes beside the description, held
  to the router by asking it: each listed route and method is not the
  router's `404` or `405`, and a source scan finds no `route` form the
  list lacks. The scan is the weak half. This procedure would replace
  both.
