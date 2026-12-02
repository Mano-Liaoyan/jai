// demo: a tour of a few Jai features in one small program.

#import "Basic";
#import "Math";
#import "String";

//
// Structs, default values, and operator overloading.
//
Vec2 :: struct {
    x, y: float;
}

operator + :: (a: Vec2, b: Vec2) -> Vec2 { return .{a.x + b.x, a.y + b.y}; }
operator * :: (a: Vec2, s: float) -> Vec2 #symmetric { return .{a.x * s, a.y * s}; }

length :: (v: Vec2) -> float { return sqrt(v.x*v.x + v.y*v.y); }

//
// Enums and `using` (composition that feels like inheritance).
//
Kind :: enum u8 { PLAYER; ENEMY; PICKUP; }

Entity :: struct {
    name:     string;
    kind:     Kind;
    position: Vec2;
    velocity: Vec2;
}

Enemy :: struct {
    using base: Entity;   // Enemy's fields include all of Entity's.
    hp := 100;            // Default value.
}

//
// Polymorphic procedures: $T is inferred at each call site.
//
sum :: (values: [] $T) -> T {
    total: T;
    for values  total += it;
    return total;
}

max_of :: (values: [] $T) -> T {
    assert(values.count > 0);
    best := values[0];
    for values  if it > best  best = it;
    return best;
}

//
// Compile-time execution: this table is computed by the compiler
// and baked into the executable as a constant.
//
PRIMES :: #run first_primes(15);

first_primes :: (n: int) -> [] int {
    result: [..] int;
    candidate := 2;
    while result.count < n {
        is_prime := true;
        for result  if candidate % it == 0 { is_prime = false; break; }
        if is_prime  array_add(*result, candidate);
        candidate += 1;
    }
    return result;
}

describe :: (k: Kind) -> string {
    if k == {
        case .PLAYER;  return "the hero";
        case .ENEMY;   return "a threat";
        case .PICKUP;  return "something shiny";
    }
    return "unknown";
}

main :: () {
    print("=== Jai demo ===\n\n");

    // --- Vectors & operators ---
    a := Vec2.{3, 4};
    b := Vec2.{1, -2};
    c := (a + b) * 2;
    print("a = %, |a| = %\n", a, length(a));
    print("(a + b) * 2 = %\n\n", c);

    // --- Dynamic arrays, enums, using ---
    entities: [..] Entity;
    defer array_free(entities);   // Runs at scope exit.

    array_add(*entities, .{name = "Ada",    kind = .PLAYER, position = .{0, 0},  velocity = .{1, 0}});
    array_add(*entities, .{name = "Coin",   kind = .PICKUP, position = .{5, 2}});

    goblin: Enemy;
    goblin.name     = "Goblin";   // Field comes from Entity via `using`.
    goblin.kind     = .ENEMY;
    goblin.position = .{10, 10};
    goblin.velocity = .{-1, -1};
    array_add(*entities, goblin.base);

    // Simulate a few steps.
    for step: 1..3 {
        for * entities  it.position = it.position + it.velocity;   // `for *` iterates by pointer.
    }

    for entities {
        print("[%] % is % at %\n", it_index, it.name, describe(it.kind), it.position);
    }
    print("Goblin hp: %\n\n", goblin.hp);

    // --- Polymorphism ---
    ints   := int.[4, 8, 15, 16, 23, 42];
    floats := float.[0.5, 1.25, 2.0];
    print("sum(ints)   = %, max = %\n", sum(ints), max_of(ints));
    print("sum(floats) = %, max = %\n\n", sum(floats), max_of(floats));

    // --- Compile-time computed constant ---
    print("First % primes (computed at compile time): %\n\n", PRIMES.count, PRIMES);

    // --- Strings & temporary storage ---
    words := split("jai is a fun language", " ");   // Allocated in temporary storage...
    builder: String_Builder;
    for < words  print_to_builder(*builder, "% ", it);   // `for <` iterates in reverse.
    reversed := builder_to_string(*builder);
    defer free(reversed);
    print("Reversed words: %\n", reversed);
    reset_temporary_storage();                            // ...freed all at once here.

    // --- Type info / introspection ---
    info := type_info(Enemy);
    print("\nEnemy has % members:\n", info.members.count);
    for info.members  print("  %: %\n", it.name, type_to_string(it.type));
}
