with Interfaces.C;
with Interfaces.C.Strings;
with System.Address_To_Access_Conversions;

package body Native_XML_SAX is
   package C renames Interfaces.C;
   package CS renames Interfaces.C.Strings;
   use type C.int;
   use type C.unsigned_long;
   use type System.Address;
   use type CS.chars_ptr;

   package Handler_Pointers is new
     System.Address_To_Access_Conversions (SAX_Handler'Class);

   function Xeno_Create (Ada_Context : System.Address) return System.Address
     with Import, Convention => C, External_Name => "xeno_xml_create";

   function Xeno_Feed
     (Ctxt      : System.Address;
      Data      : System.Address;
      Length    : C.unsigned_long;
      Terminate_Parse : C.int) return C.int
     with Import, Convention => C, External_Name => "xeno_xml_feed";

   procedure Xeno_Stop (Ctxt : System.Address)
     with Import, Convention => C, External_Name => "xeno_xml_stop";

   function Xeno_Well_Formed (Ctxt : System.Address) return C.int
     with Import, Convention => C, External_Name => "xeno_xml_well_formed";

   procedure Xeno_Free (Ctxt : System.Address)
     with Import, Convention => C, External_Name => "xeno_xml_free";

   function Xeno_Attr_Value
     (Atts : System.Address;
      Name : CS.chars_ptr) return CS.chars_ptr
     with Import, Convention => C, External_Name => "xeno_xml_attr_value";

   function Xeno_Attrs_Total_Bytes
     (Atts : System.Address) return C.unsigned_long
     with Import, Convention => C, External_Name => "xeno_xml_attrs_total_bytes";

   function To_String
     (Item : CS.chars_ptr; Length : C.int) return String
   is
   begin
      if Item = CS.Null_Ptr or else Length <= 0 then
         return "";
      end if;
      return CS.Value (Item, C.size_t (Length));
   end To_String;

   function To_String (Item : CS.chars_ptr) return String is
   begin
      if Item = CS.Null_Ptr then
         return "";
      end if;
      return CS.Value (Item);
   end To_String;

   function Attribute_Value
     (Atts : System.Address;
      Name : String) return String
   is
      C_Name : CS.chars_ptr := CS.New_String (Name);
   begin
      declare
         Result : constant String :=
           To_String (Xeno_Attr_Value (Atts, C_Name));
      begin
         CS.Free (C_Name);
         return Result;
      end;
   exception
      when others =>
         CS.Free (C_Name);
         raise;
   end Attribute_Value;

   function Attributes_Total_Bytes (Atts : System.Address) return Natural is
   begin
      return Natural (Xeno_Attrs_Total_Bytes (Atts));
   end Attributes_Total_Bytes;

   function Create (Handler : in out SAX_Handler'Class) return Boolean is
   begin
      Handler.Ctxt := Xeno_Create (Handler'Address);
      return Handler.Ctxt /= System.Null_Address;
   end Create;

   function Feed
     (Handler    : in out SAX_Handler'Class;
      Data       : String;
      Last_Chunk : Boolean) return Boolean
   is
      Result : C.int;
   begin
      if Data'Length = 0 then
         Result := Xeno_Feed
           (Handler.Ctxt, System.Null_Address, 0,
            (if Last_Chunk then 1 else 0));
      else
         Result := Xeno_Feed
           (Handler.Ctxt, Data'Address, C.unsigned_long (Data'Length),
            (if Last_Chunk then 1 else 0));
      end if;
      return Result = 0 and then not Handler.Stopped
        and then not Handler.Had_Problem;
   end Feed;

   procedure Stop (Handler : in out SAX_Handler'Class) is
   begin
      Handler.Stopped := True;
      if Handler.Ctxt /= System.Null_Address then
         Xeno_Stop (Handler.Ctxt);
      end if;
   end Stop;

   function Well_Formed (Handler : SAX_Handler'Class) return Boolean is
   begin
      return not Handler.Had_Problem
        and then Xeno_Well_Formed (Handler.Ctxt) /= 0;
   end Well_Formed;

   overriding procedure Finalize (Handler : in out SAX_Handler) is
   begin
      if Handler.Ctxt /= System.Null_Address then
         Xeno_Free (Handler.Ctxt);
         Handler.Ctxt := System.Null_Address;
      end if;
   end Finalize;

   procedure On_Start_Element
     (Ctx  : System.Address;
      Name : CS.chars_ptr;
      Atts : System.Address)
     with Export, Convention => C, External_Name => "xeno_xml_on_start_element";

   procedure On_End_Element
     (Ctx  : System.Address;
      Name : CS.chars_ptr)
     with Export, Convention => C, External_Name => "xeno_xml_on_end_element";

   procedure On_Characters
     (Ctx : System.Address;
      Ch  : CS.chars_ptr;
      Len : C.int)
     with Export, Convention => C, External_Name => "xeno_xml_on_characters";

   procedure On_Ignorable_Whitespace
     (Ctx : System.Address;
      Ch  : CS.chars_ptr;
      Len : C.int)
     with Export, Convention => C,
       External_Name => "xeno_xml_on_ignorable_whitespace";

   procedure On_Comment
     (Ctx   : System.Address;
      Value : CS.chars_ptr)
     with Export, Convention => C, External_Name => "xeno_xml_on_comment";

   procedure On_PI
     (Ctx    : System.Address;
      Target : CS.chars_ptr;
      Data   : CS.chars_ptr)
     with Export, Convention => C, External_Name => "xeno_xml_on_pi";

   procedure On_Internal_Subset
     (Ctx         : System.Address;
      Name        : CS.chars_ptr;
      External_Id : CS.chars_ptr;
      System_Id   : CS.chars_ptr)
     with Export, Convention => C,
       External_Name => "xeno_xml_on_internal_subset";

   procedure On_Problem (Ctx : System.Address)
     with Export, Convention => C, External_Name => "xeno_xml_on_problem";

   function Handler_At (Ctx : System.Address) return Handler_Pointers.Object_Pointer
   is (Handler_Pointers.To_Pointer (Ctx));

   procedure On_Start_Element
     (Ctx  : System.Address;
      Name : CS.chars_ptr;
      Atts : System.Address)
   is
      H : constant Handler_Pointers.Object_Pointer := Handler_At (Ctx);
   begin
      if not H.Stopped then
         H.Start_Element (To_String (Name), Atts);
      end if;
   exception
      when others =>
         H.Had_Problem := True;
   end On_Start_Element;

   procedure On_End_Element
     (Ctx  : System.Address;
      Name : CS.chars_ptr)
   is
      H : constant Handler_Pointers.Object_Pointer := Handler_At (Ctx);
   begin
      if not H.Stopped then
         H.End_Element (To_String (Name));
      end if;
   exception
      when others =>
         H.Had_Problem := True;
   end On_End_Element;

   procedure On_Characters
     (Ctx : System.Address;
      Ch  : CS.chars_ptr;
      Len : C.int)
   is
      H : constant Handler_Pointers.Object_Pointer := Handler_At (Ctx);
   begin
      if not H.Stopped then
         H.Characters (To_String (Ch, Len));
      end if;
   exception
      when others =>
         H.Had_Problem := True;
   end On_Characters;

   procedure On_Ignorable_Whitespace
     (Ctx : System.Address;
      Ch  : CS.chars_ptr;
      Len : C.int)
   is
      H : constant Handler_Pointers.Object_Pointer := Handler_At (Ctx);
   begin
      if not H.Stopped then
         H.Ignorable_Whitespace (To_String (Ch, Len));
      end if;
   exception
      when others =>
         H.Had_Problem := True;
   end On_Ignorable_Whitespace;

   procedure On_Comment
     (Ctx   : System.Address;
      Value : CS.chars_ptr)
   is
      H : constant Handler_Pointers.Object_Pointer := Handler_At (Ctx);
   begin
      if not H.Stopped then
         H.Comment (To_String (Value));
      end if;
   exception
      when others =>
         H.Had_Problem := True;
   end On_Comment;

   procedure On_PI
     (Ctx    : System.Address;
      Target : CS.chars_ptr;
      Data   : CS.chars_ptr)
   is
      H : constant Handler_Pointers.Object_Pointer := Handler_At (Ctx);
   begin
      if not H.Stopped then
         H.Processing_Instruction (To_String (Target), To_String (Data));
      end if;
   exception
      when others =>
         H.Had_Problem := True;
   end On_PI;

   procedure On_Internal_Subset
     (Ctx         : System.Address;
      Name        : CS.chars_ptr;
      External_Id : CS.chars_ptr;
      System_Id   : CS.chars_ptr)
   is
      H : constant Handler_Pointers.Object_Pointer := Handler_At (Ctx);
   begin
      if not H.Stopped then
         H.Start_DTD
           (To_String (Name), To_String (External_Id), To_String (System_Id));
      end if;
   exception
      when others =>
         H.Had_Problem := True;
   end On_Internal_Subset;

   procedure On_Problem (Ctx : System.Address) is
      H : constant Handler_Pointers.Object_Pointer := Handler_At (Ctx);
   begin
      H.Had_Problem := True;
   end On_Problem;
end Native_XML_SAX;
