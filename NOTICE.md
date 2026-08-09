# Third-party code

`vendor/bc7enc/` holds `bc7enc` by Richard Geldreich, Jr., under MIT or public
domain at the user's choice; `vendor/bc7enc/LICENSE` is the text as it shipped.
Attribution is requested by the author and is given here.

Two files in that directory are not his: `lenore_bc.h` and `lenore_bc.cpp`, the
row-at-a-time surface this module calls the encoder through. They are ours and
carry this repository's licence.

Nothing in `vendor/` is modified. It is vendored rather than fetched because a
block encoder is a large, stable piece of work with no reason to move, and
because the number this module exists to produce has to be comparable against a
reference that links the same encoder.
