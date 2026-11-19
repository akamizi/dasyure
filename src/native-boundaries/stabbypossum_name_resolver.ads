--  The name of a remote server, resolved with a deadline.
--
--  getaddrinfo(3) takes no deadline and cannot be interrupted: a resolver
--  that does not answer held the caller as long as libc's own retries
--  went on, half a minute and more, and a delivery lane with it.  The
--  lookup runs on one of a few resolver tasks; the caller waits for it at
--  most Deadline, its wait for a free task included, and past it has no
--  answer, which every caller already takes as a name that does not
--  resolve for now.  The answer that comes later is thrown away.  When
--  every resolver task is stuck, callers still return at the deadline.

with GNAT.Sockets;

package Stabbypossum_Name_Resolver is

   Deadline : constant Duration := 5.0;

   Max_Addresses : constant := 8;
   type Address_Array is
     array (1 .. Max_Addresses) of GNAT.Sockets.Inet_Addr_Type;

   --  Count = 0: the name did not resolve, or not within the deadline
   --  (Timed_Out).  IPv4 and IPv6 addresses, in the order libc gave them.
   type Answer is record
      Count     : Natural := 0;
      Addresses : Address_Array;
      Timed_Out : Boolean := False;
   end record;

   function Lookup (Host : String) return Answer;

   --  For the tests only: called on the resolver task, before libc, with
   --  the name about to be looked up; a hook that waits is a resolver
   --  that does not answer.
   type Fault_Hook is access procedure (Host : String);
   Before_Lookup : Fault_Hook := null
     with Atomic;

end Stabbypossum_Name_Resolver;
