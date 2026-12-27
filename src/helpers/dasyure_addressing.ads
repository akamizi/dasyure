with Dasyure_JSON;

--  Who an ActivityStreams message is addressed to: one place for the
--  public address and for the test every module made with its own copy.
package Dasyure_Addressing is

   --  The public, as this server writes it.
   Public_Address : constant String :=
     "https://www.w3.org/ns/activitystreams#Public";

   --  Address is the public in any spelling a message may use: the whole
   --  one, "as:Public" (Ghost's) or "Public" (ActivityPub, 5.6).
   function Is_Public_Name (Address : String) return Boolean is
     (Address in Public_Address | "as:Public" | "Public");

   --  Value names Address: as a string or an object whose id it is, alone
   --  or in a list.
   function Lists
     (Value   : Dasyure_JSON.Value;
      Address : String) return Boolean;

   --  The same for the public, in any spelling.
   function Lists_Public (Value : Dasyure_JSON.Value) return Boolean;

   --  The public is in the message's to or cc.
   function Is_Public (Message : Dasyure_JSON.Value) return Boolean;

   --  The public is in the message's to.
   function Is_Public_To (Message : Dasyure_JSON.Value) return Boolean;

   --  The public is in the message's cc.
   function Is_Public_CC (Message : Dasyure_JSON.Value) return Boolean;

end Dasyure_Addressing;
