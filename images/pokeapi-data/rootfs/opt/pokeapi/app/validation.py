"""Validation of Pokedex documents (lab 3, section 3).

Two kinds of errors are distinguished:
    SyntaxViolation -> 400 Bad Request: wrong structure (missing or extra
                       fields, wrong JSON types).
    RuleViolation   -> 422 Unprocessable Entity: well-formed JSON that breaks
                       a rule (ranges, patterns, enumerations, cross-field rules).
"""
import re

MIN_DEX, MAX_DEX = 1, 1025

POKEMON_NAME_RE = re.compile(r"^[A-Za-z\s\-'.]{2,20}$")
DEX_PARAM_RE = re.compile(r"^[1-9][0-9]*$")

VALID_TYPES = {
    "normal", "fire", "water", "grass", "electric", "ice", "fighting",
    "poison", "ground", "flying", "psychic", "bug", "rock", "ghost",
    "dragon", "dark", "steel", "fairy",
}

POKEMON_FIELDS = {"dex", "name", "types", "attacks"}
ATTACK_FIELDS = {"name", "type", "level"}


class SyntaxViolation(ValueError):
    """Malformed document -> 400."""


class RuleViolation(ValueError):
    """Well-formed document that breaks a validation rule -> 422."""


def _is_int(value) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _check_fields(obj: dict, expected: set, where: str) -> None:
    extra = set(obj) - expected
    if extra:
        raise SyntaxViolation(f"Extra fields not allowed{where}: {', '.join(sorted(extra))}")
    for field in sorted(expected):
        if field not in obj:
            raise SyntaxViolation(f"Missing required field '{field}'{where}")


def parse_dex_param(dex_str: str) -> int:
    """{dex} in the URL: strict positive integer (rejects '025', 'abc', '+1',
    '../x') -> 400; outside [1, 1025] -> 422."""
    if not DEX_PARAM_RE.fullmatch(dex_str):
        raise SyntaxViolation("Invalid dex: must be a strict positive integer")
    dex = int(dex_str)
    if not MIN_DEX <= dex <= MAX_DEX:
        raise RuleViolation(f"dex must be an integer between {MIN_DEX} and {MAX_DEX}")
    return dex


def validate_pokemon(doc: dict, url_dex: int) -> None:
    """Raise SyntaxViolation / RuleViolation if the document is not valid."""
    _check_fields(doc, POKEMON_FIELDS, "")

    # dex
    dex = doc["dex"]
    if not _is_int(dex):
        raise SyntaxViolation("'dex' must be an integer")
    if not MIN_DEX <= dex <= MAX_DEX:
        raise RuleViolation(f"'dex' must be between {MIN_DEX} and {MAX_DEX}")
    if dex != url_dex:
        raise RuleViolation("'dex' in body does not match the URL")

    # name
    name = doc["name"]
    if not isinstance(name, str):
        raise SyntaxViolation("'name' must be a string")
    if not POKEMON_NAME_RE.match(name):
        raise RuleViolation(
            "'name' must be 2 to 20 characters (letters, spaces, hyphens, apostrophes, or periods)"
        )

    # types
    types = doc["types"]
    if not isinstance(types, list):
        raise SyntaxViolation("'types' must be a list")
    if not 1 <= len(types) <= 2:
        raise RuleViolation("'types' must contain 1 or 2 elements")
    for t in types:
        if not isinstance(t, str) or t not in VALID_TYPES:
            raise RuleViolation(f"Invalid Pokémon type: {t!r}")
    if len(types) == 2 and types[0] == types[1]:          # cross-field rule 1
        raise RuleViolation("A Pokémon cannot have two identical types")

    # attacks
    attacks = doc["attacks"]
    if not isinstance(attacks, list):
        raise SyntaxViolation("'attacks' must be a list")
    if not 1 <= len(attacks) <= 20:
        raise RuleViolation("'attacks' must contain between 1 and 20 elements")

    seen_names = set()
    for i, attack in enumerate(attacks, start=1):
        where = f" in attack #{i}"
        if not isinstance(attack, dict):
            raise SyntaxViolation(f"Attack #{i} must be an object")
        _check_fields(attack, ATTACK_FIELDS, where)

        attack_name = attack["name"]
        if not isinstance(attack_name, str):
            raise SyntaxViolation(f"Attack #{i} 'name' must be a string")
        if not 2 <= len(attack_name) <= 30:
            raise RuleViolation(f"Attack #{i} 'name' must be 2 to 30 characters")
        if attack_name in seen_names:                     # cross-field rule 2
            raise RuleViolation(f"Duplicate attack name: {attack_name!r}")
        seen_names.add(attack_name)

        attack_type = attack["type"]
        if not isinstance(attack_type, str) or attack_type not in VALID_TYPES:
            raise RuleViolation(f"Attack #{i} has invalid type: {attack_type!r}")

        level = attack["level"]
        if not _is_int(level):
            raise SyntaxViolation(f"Attack #{i} 'level' must be an integer")
        if not 1 <= level <= 100:
            raise RuleViolation(f"Attack #{i} 'level' must be between 1 and 100")
