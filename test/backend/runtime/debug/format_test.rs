use mink_runtime::debug::format::{OBJECT_ID_UNSUPPORTED, ValueFormat};

fn shown(expression: &str, value: &str, type_name: &str) -> String {
    let (_, format) = ValueFormat::parse(expression).expect(expression);
    format.apply(value.to_string(), type_name)
}

#[test]
fn specifiers_are_split_from_the_expression_only_at_the_top_level() {
    for (input, base) in [
        ("x,h", "x"),
        ("x , nq , raw", "x"),
        ("Add(a, b),d", "Add(a, b)"),
        ("map[1, 2]", "map[1, 2]"),
        ("new[] { 1, 2 }", "new[] { 1, 2 }"),
        (r#""a,h""#, r#""a,h""#),
        (r#""a\",h",nq"#, r#""a\",h""#),
        (r#"@"c:\",nq"#, r#"@"c:\""#),
        (r#"Find(',').Name,ac"#, r#"Find(',').Name"#),
        ("default(Dictionary<int, string>)", "default(Dictionary<int, string>)"),
        (r#"$"{total,5}""#, r#"$"{total,5}""#),
    ] {
        assert_eq!(ValueFormat::parse(input).expect(input).0, base, "{input}");
    }
    let unknown = ValueFormat::parse("x,hex").unwrap_err();
    assert!(unknown.contains("',hex'"), "{unknown}");
    assert!(ValueFormat::parse(",h").is_err());
    assert!(ValueFormat::parse("x,raw").unwrap().1.raw);
}

#[test]
fn integers_are_formatted_by_width_and_signedness() {
    assert_eq!(shown("x,h", "-42", "int"), "0xffffffd6");
    assert_eq!(shown("x,h", "-128", "sbyte"), "0x80");
    assert_eq!(shown("x,h", "18446744073709551615", "ulong"), "0xffffffffffffffff");
    assert_eq!(shown("x,h", "-9223372036854775808", "long"), "0x8000000000000000");
    assert_eq!(shown("x,h", "9007199254740993", "long?"), "0x0020000000000001");
    assert_eq!(shown("x,d", "0xffffffd6", "int"), "-42");
    assert_eq!(shown("x,d", "0xff", "byte"), "255");
    assert_eq!(shown("x,h", "1.5", "double"), "1.5");
    assert_eq!(shown("x,h", "{int[2]}", "int[]"), "{int[2]}");
}

#[test]
fn nq_removes_only_the_enclosing_quotes() {
    assert_eq!(shown("s,nq", r#""a\"b\ncafé""#, "string"), r#"a\"b\ncafé"#);
    assert_eq!(shown("s,nq", "null", "string"), "null");
    assert_eq!(shown("s", r#""kept""#, "string"), r#""kept""#);
}

#[test]
fn object_ids_are_explained_and_other_dollar_uses_are_not() {
    for expression in ["$1", "$2.Name", "Same($12, x),h"] {
        assert_eq!(
            ValueFormat::parse(expression).unwrap_err(),
            OBJECT_ID_UNSUPPORTED
        );
    }
    for expression in ["$exception", r#"$"{x}""#, r#""costs $1""#] {
        assert!(ValueFormat::parse(expression).is_ok(), "{expression}");
    }
}
