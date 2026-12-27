package body Dasyure_Addressing is

   use Dasyure_JSON;
   use type Dasyure_JSON.Value_Kind;

   --  The address an entry gives, empty when it gives none.
   function Address_Of (Item : Dasyure_JSON.Value) return String is
   begin
      case Kind (Item) is
         when String_Value =>
            return As_String (Item);
         when Object_Value =>
            if Has_Field (Item, "id")
              and then Kind (Field (Item, "id")) = String_Value
            then
               return As_String (Field (Item, "id"));
            end if;
            return "";
         when others =>
            return "";
      end case;
   end Address_Of;

   generic
      with function Wanted (Address : String) return Boolean;
   function Any_Entry (Value : Dasyure_JSON.Value) return Boolean;

   function Any_Entry (Value : Dasyure_JSON.Value) return Boolean is
     (if Kind (Value) = Array_Value
      then (for some Index in 1 .. Length (Value) =>
              Wanted (Address_Of (Element (Value, Index))))
      else Wanted (Address_Of (Value)));

   function Lists
     (Value   : Dasyure_JSON.Value;
      Address : String) return Boolean
   is
      function Same (Other : String) return Boolean is
        (Other /= "" and then Other = Address);
      function Any_Same is new Any_Entry (Same);
   begin
      return Any_Same (Value);
   end Lists;

   function Any_Public is new Any_Entry (Is_Public_Name);

   function Lists_Public (Value : Dasyure_JSON.Value) return Boolean is
     (Any_Public (Value));

   function Addressed
     (Message : Dasyure_JSON.Value;
      Name    : String) return Boolean is
     (Kind (Message) = Object_Value
      and then Has_Field (Message, Name)
      and then Lists_Public (Field (Message, Name)));

   function Is_Public (Message : Dasyure_JSON.Value) return Boolean is
     (Addressed (Message, "to") or else Addressed (Message, "cc"));

   function Is_Public_To (Message : Dasyure_JSON.Value) return Boolean is
     (Addressed (Message, "to"));

   function Is_Public_CC (Message : Dasyure_JSON.Value) return Boolean is
     (Addressed (Message, "cc"));

end Dasyure_Addressing;
