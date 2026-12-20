locals {
  subnets = {
    public-a = {
      az     = "a"
      netnum = 1
      tier   = "public"
    }

    public-b = {
      az     = "b"
      netnum = 2
      tier   = "public"
    }

    app-a = {
      az     = "a"
      netnum = 10
      tier   = "app"
    }

    app-b = {
      az     = "b"
      netnum = 20
      tier   = "app"
    }

    rds-a = {
      az     = "a"
      netnum = 100
      tier   = "rds"
    }

    rds-b = {
      az     = "b"
      netnum = 120
      tier   = "rds"
    }

    redis-a = {
      az     = "a"
      netnum = 110
      tier   = "redis"
    }

    redis-b = {
      az     = "b"
      netnum = 130
      tier   = "redis"
    }
  }
}