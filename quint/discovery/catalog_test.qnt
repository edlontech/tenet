module catalog_test {
  import catalog as c from "./catalog"
  import evidence.* from "./evidence"
  pure val s = {counters:[0,1,2], numbers:[], facts:[3,4,5], tags:[0,1,2]}
  run threeTest = c::page(s,Set(1),0,10000).length() == 12
  run sixTest = c::page({...s,counters:range(0,6)},Set(1),0,10000).length() == 500
  run pagesTest = {
    val fs = Set(5,2,4,1,3)
    val schema = {...s,numbers:[6]}
    val xs = c::page(schema,fs,0,10000)
    and {
      asSet(xs).size() == xs.length(),
      xs.length() == c::countRules(schema,fs),
      xs == c::page(schema,Set(1,2,3,4,5),0,17).concat(c::page(schema,fs,17,10000)),
    }
  }
  run capTest = and {
    c::countRules({...s,numbers:range(0,5000)},Set(5)) == 10000,
    c::countRules({...s,numbers:range(0,5001)},Set(5)) == 10001,
    c::page({...s,counters:range(0,1000)},Set(1),0,10) == [],
  }
}
